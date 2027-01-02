#if TASKS
  import Foundation
  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  enum ListRenameTarget: Equatable {
    case title(String), sidebar(String)
  }

  enum ListAppearancePalette {
    static let defaultIcon = "list.bullet"

    /// Explicit outline-to-filled symbol mapping for preserving legacy stored collection icon names.
    private static let filledSymbolMap: [String: String] = [
      "folder": "folder.fill",
      "house": "house.fill",
      "cart": "cart.fill",
      "heart": "heart.fill",
      "book.closed": "book.closed.fill",
      "briefcase": "briefcase.fill",
      "hammer": "hammer.fill",
      "wrench.and.screwdriver": "wrench.and.screwdriver.fill",
      "star": "star.fill",
      "flag": "flag.fill",
      "tray": "tray.fill",
      "creditcard": "creditcard.fill",
      "leaf": "leaf.fill",
      "graduationcap": "graduationcap.fill",
    ]

    static let icons: [(symbol: String, name: String)] = [
      ("list.bullet", String(localized: "List")),
      ("checklist", String(localized: "Checklist")),
      ("folder.fill", String(localized: "Folder")),
      ("house.fill", String(localized: "Home")),
      ("cart.fill", String(localized: "Shopping")),
      ("heart.fill", String(localized: "Heart")),
      ("book.closed.fill", String(localized: "Book")),
      ("briefcase.fill", String(localized: "Briefcase")),
      ("hammer.fill", String(localized: "Hammer")),
      ("wrench.and.screwdriver.fill", String(localized: "Tools")),
      ("laptopcomputer", String(localized: "Laptop")),
      ("sparkles", String(localized: "Sparkles")),
      ("star.fill", String(localized: "Star")),
      ("flag.fill", String(localized: "Flag")),
      ("calendar", String(localized: "Calendar")),
      ("tray.fill", String(localized: "Inbox")),
      ("creditcard.fill", String(localized: "Credit card")),
      ("leaf.fill", String(localized: "Leaf")),
      ("figure.run", String(localized: "Running")),
      ("music.note", String(localized: "Music")),
      ("airplane", String(localized: "Travel")),
      ("graduationcap.fill", String(localized: "Education")),
    ]

    static let colors: [(id: String, name: String, color: HaruColors.Native)] =
      [("default", String(localized: "Default"), HaruColors.navAllTasks)]
      + HaruPaletteColor.allCases.map { ($0.rawValue, $0.localizedName, $0.color) }

    static func resolvedSymbol(for stored: String?) -> String {
      guard let stored, !stored.isEmpty else { return defaultIcon }
      return filledSymbolMap[stored] ?? stored
    }

    static func color(for key: String?) -> HaruColors.Native {
      guard let key, !key.isEmpty, key != "default" else { return HaruColors.navAllTasks }
      return HaruPaletteColor(rawValue: key.lowercased())?.color ?? HaruColors.navAllTasks
    }

    static func colorName(for key: String?) -> String {
      guard let key, !key.isEmpty, key != "default" else { return String(localized: "Default") }
      return HaruPaletteColor(rawValue: key.lowercased())?.localizedName ?? String(localized: "Default")
    }
  }

  extension CollectionRecord {
    var listIconName: String {
      ListAppearancePalette.resolvedSymbol(for: icon)
    }
    var listTintColor: HaruColors.Native {
      ListAppearancePalette.color(for: color)
    }
  }

  /// Flattened hierarchical list entry for pickers (New list parent picker, Move to… picker).
  struct FlattenedListOption: Identifiable {
    let list: CollectionRecord
    let depth: Int
    var id: String { list.id }
  }

  extension Catalog {
    func flattenedLists() -> [FlattenedListOption] {
      var out = [FlattenedListOption]()
      func walk(parentID: String?, depth: Int) {
        for child in listChildren(of: parentID) {
          out.append(FlattenedListOption(list: child, depth: depth))
          walk(parentID: child.id, depth: depth + 1)
        }
      }
      walk(parentID: nil, depth: 0)
      return out
    }
  }

  #if os(macOS)

    private final class ListColorSwatchButton: NSButton {
      let swatch: HaruPaletteColor
      var isChosen = false { didSet { needsDisplay = true } }
      var onPick: (() -> Void)?

      init(swatch: HaruPaletteColor, onPick: @escaping () -> Void) {
        self.swatch = swatch
        self.onPick = onPick
        super.init(frame: .zero)
        title = ""
        isBordered = false
        toolTip = swatch.localizedName
        setAccessibilityLabel(swatch.localizedName)
        target = self
        action = #selector(pressed)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic swatch") }

      @objc private func pressed() { onPick?() }

      override func draw(_ dirtyRect: NSRect) {
        let dot = CGRect(x: (bounds.width - 20) / 2, y: (bounds.height - 20) / 2, width: 20, height: 20)
        swatch.color.setFill()
        NSBezierPath(ovalIn: dot).fill()
        if isChosen {
          let ring = dot.insetBy(dx: -3, dy: -3)
          HaruColors.primaryTone(opacity: 0.85).setStroke()
          let path = NSBezierPath(ovalIn: ring)
          path.lineWidth = 2
          path.stroke()
        }
      }
    }

    private final class ListIconTileButton: NSButton {
      let symbol: String
      var isChosen = false { didSet { updateStyle() } }
      var tint: NSColor = HaruColors.navAllTasks { didSet { updateStyle() } }
      var onPick: (() -> Void)?

      init(symbol: String, name: String, onPick: @escaping () -> Void) {
        self.symbol = symbol
        self.onPick = onPick
        super.init(frame: .zero)
        title = ""
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 6
        toolTip = name
        setAccessibilityLabel(name)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
          .withSymbolConfiguration(.init(pointSize: 13.5, weight: .regular))
        target = self
        action = #selector(pressed)
        updateStyle()
      }

      required init?(coder: NSCoder) { fatalError("Programmatic icon tile") }

      @objc private func pressed() { onPick?() }

      override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStyle()
      }

      func updateStyle() {
        contentTintColor = isChosen ? tint : HaruColors.textSecondary
        effectiveAppearance.performAsCurrentDrawingAppearance {
          layer?.backgroundColor = (isChosen ? HaruColors.surfaceSelected : HaruColors.primaryTone(opacity: 0.04)).cgColor
        }
      }
    }

    private final class MacColorPickerGrid: NSStackView {
      var selectedColor: String? {
        didSet { refresh() }
      }
      var onChange: ((String?) -> Void)?
      private let nameLabel = NSTextField(labelWithString: "")
      private let defaultButton = NSButton()
      private var buttons: [ListColorSwatchButton] = []

      init(selectedColor: String?, onChange: @escaping (String?) -> Void) {
        self.selectedColor = selectedColor
        self.onChange = onChange
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8

        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6
        let caption = NSTextField(labelWithString: String(localized: "Color"))
        caption.font = HaruTypography.sectionCaption
        caption.textColor = HaruColors.textSecondary
        nameLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        nameLabel.textColor = HaruColors.textPrimary
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        defaultButton.title = String(localized: "Default color")
        defaultButton.bezelStyle = .rounded
        defaultButton.controlSize = .small
        defaultButton.target = self
        defaultButton.action = #selector(resetDefault)
        header.addArrangedSubview(caption)
        header.addArrangedSubview(nameLabel)
        header.addArrangedSubview(spacer)
        header.addArrangedSubview(defaultButton)
        addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

        let all = HaruPaletteColor.allCases
        for start in stride(from: 0, to: all.count, by: 8) {
          let row = NSStackView()
          row.orientation = .horizontal
          row.spacing = 6
          for swatch in all[start..<min(start + 8, all.count)] {
            let btn = ListColorSwatchButton(swatch: swatch) { [weak self] in
              self?.selectedColor = swatch.rawValue
              self?.onChange?(swatch.rawValue)
            }
            btn.widthAnchor.constraint(equalToConstant: 28).isActive = true
            btn.heightAnchor.constraint(equalToConstant: 28).isActive = true
            row.addArrangedSubview(btn)
            buttons.append(btn)
          }
          addArrangedSubview(row)
        }
        refresh()
      }

      required init?(coder: NSCoder) { fatalError("Programmatic MacColorPickerGrid") }

      @objc private func resetDefault() {
        selectedColor = nil
        onChange?(nil)
      }

      func refresh() {
        nameLabel.stringValue = ListAppearancePalette.colorName(for: selectedColor)
        for btn in buttons {
          btn.isChosen = selectedColor?.lowercased() == btn.swatch.rawValue
        }
      }
    }

    private final class MacIconPickerGrid: NSStackView {
      var selectedIcon: String? { didSet { refresh() } }
      var selectedColor: String? { didSet { refresh() } }
      var onChange: ((String?) -> Void)?
      private var buttons: [ListIconTileButton] = []

      init(selectedIcon: String?, selectedColor: String?, onChange: @escaping (String?) -> Void) {
        self.selectedIcon = selectedIcon
        self.selectedColor = selectedColor
        self.onChange = onChange
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8

        let caption = NSTextField(labelWithString: String(localized: "Icon"))
        caption.font = HaruTypography.sectionCaption
        caption.textColor = HaruColors.textSecondary
        addArrangedSubview(caption)

        let all = ListAppearancePalette.icons
        for start in stride(from: 0, to: all.count, by: 8) {
          let row = NSStackView()
          row.orientation = .horizontal
          row.spacing = 6
          for option in all[start..<min(start + 8, all.count)] {
            let btn = ListIconTileButton(symbol: option.symbol, name: option.name) { [weak self] in
              let next = option.symbol == ListAppearancePalette.defaultIcon ? nil : option.symbol
              self?.selectedIcon = next
              self?.onChange?(next)
            }
            btn.widthAnchor.constraint(equalToConstant: 30).isActive = true
            btn.heightAnchor.constraint(equalToConstant: 30).isActive = true
            row.addArrangedSubview(btn)
            buttons.append(btn)
          }
          addArrangedSubview(row)
        }
        refresh()
      }

      required init?(coder: NSCoder) { fatalError("Programmatic MacIconPickerGrid") }

      func refresh() {
        let resolved = ListAppearancePalette.resolvedSymbol(for: selectedIcon)
        let tint = ListAppearancePalette.color(for: selectedColor)
        for btn in buttons {
          btn.tint = tint
          btn.isChosen = btn.symbol == resolved
        }
      }
    }

    private func closeMacSheet(_ controller: NSViewController) {
      if let sheet = controller.view.window, let parent = sheet.sheetParent {
        parent.endSheet(sheet)
      } else {
        controller.dismiss(nil)
      }
    }

    /// Effortless list creation sheet: requires only a name; icon, color, and parent are optional.
    final class NewListSheet: NSViewController, NSTextFieldDelegate {
      private let w: TaskList
      private let onCreated: (CollectionRecord) -> Void
      private var parentID: String?
      private var icon: String?
      private var color: String?

      private let iconPreview = NSImageView()
      private let nameField = NSTextField()
      private let parentPopup = NSPopUpButton(frame: .zero, pullsDown: false)
      private var parentIDs: [String?] = [nil]
      private let createButton = NSButton()
      private var iconGrid: MacIconPickerGrid?

      init(
        w: TaskList,
        initialParentID: String? = nil,
        onCreated: @escaping (CollectionRecord) -> Void
      ) {
        self.w = w
        self.parentID = initialParentID
        self.onCreated = onCreated
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic NewListSheet") }

      override func loadView() {
        let root = DesktopSurface(HaruColors.surfaceBase)
        preferredContentSize = CGSize(width: 340, height: 470)
        root.frame = NSRect(origin: .zero, size: preferredContentSize)
        view = root

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
          stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
          stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
          stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
          stack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -20),
        ])

        let heading = NSTextField(labelWithString: String(localized: "New list"))
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        heading.textColor = HaruColors.textPrimary
        stack.addArrangedSubview(heading)

        let nameLabel = NSTextField(labelWithString: String(localized: "Name"))
        nameLabel.font = HaruTypography.sectionCaption
        nameLabel.textColor = HaruColors.textSecondary
        stack.addArrangedSubview(nameLabel)

        let nameRow = NSStackView()
        nameRow.orientation = .horizontal
        nameRow.alignment = .centerY
        nameRow.spacing = 8
        iconPreview.widthAnchor.constraint(equalToConstant: 18).isActive = true
        iconPreview.heightAnchor.constraint(equalToConstant: 18).isActive = true
        nameField.placeholderString = String(localized: "List name")
        nameField.bezelStyle = .roundedBezel
        nameField.font = HaruTypography.input
        nameField.delegate = self
        nameField.target = self
        nameField.action = #selector(submit)
        nameRow.addArrangedSubview(iconPreview)
        nameRow.addArrangedSubview(nameField)
        stack.addArrangedSubview(nameRow)
        nameRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let insideLabel = NSTextField(labelWithString: String(localized: "Inside"))
        insideLabel.font = HaruTypography.sectionCaption
        insideLabel.textColor = HaruColors.textSecondary
        stack.addArrangedSubview(insideLabel)

        parentPopup.addItem(withTitle: String(localized: "No parent (Root)"))
        var selectedIdx = 0
        let eligible = w.catalog.flattenedLists().filter { w.catalog.canCreateChildList(under: $0.list.id) }
        for opt in eligible {
          parentIDs.append(opt.list.id)
          parentPopup.addItem(withTitle: String(repeating: "  ", count: opt.depth) + opt.list.name)
          if opt.list.id == parentID { selectedIdx = parentIDs.count - 1 }
        }
        parentPopup.selectItem(at: selectedIdx)
        parentPopup.target = self
        parentPopup.action = #selector(parentChanged)
        stack.addArrangedSubview(parentPopup)
        parentPopup.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let colorGrid = MacColorPickerGrid(selectedColor: color) { [weak self] chosen in
          self?.color = chosen
          self?.iconGrid?.selectedColor = chosen
          self?.updatePreview()
        }
        stack.addArrangedSubview(colorGrid)
        colorGrid.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let iGrid = MacIconPickerGrid(selectedIcon: icon, selectedColor: color) { [weak self] chosen in
          self?.icon = chosen
          self?.updatePreview()
        }
        iconGrid = iGrid
        stack.addArrangedSubview(iGrid)
        iGrid.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.spacing = 8
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let cancelBtn = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancelTapped))
        cancelBtn.bezelStyle = .rounded
        cancelBtn.keyEquivalent = "\u{1b}"
        createButton.title = String(localized: "Create list")
        createButton.bezelStyle = .rounded
        createButton.bezelColor = HaruColors.primaryAction
        createButton.contentTintColor = HaruColors.onPrimaryAction
        createButton.keyEquivalent = "\r"
        createButton.target = self
        createButton.action = #selector(submit)
        createButton.isEnabled = false
        footer.addArrangedSubview(spacer)
        footer.addArrangedSubview(cancelBtn)
        footer.addArrangedSubview(createButton)
        stack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        updatePreview()
      }

      override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(nameField)
      }

      override func cancelOperation(_ sender: Any?) { closeMacSheet(self) }

      private var canSubmit: Bool {
        !nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          && w.catalog.canCreateChildList(under: parentID)
      }

      private func updatePreview() {
        iconPreview.image = NSImage(
          systemSymbolName: ListAppearancePalette.resolvedSymbol(for: icon),
          accessibilityDescription: nil
        )
        iconPreview.contentTintColor = ListAppearancePalette.color(for: color)
        createButton.isEnabled = canSubmit
      }

      func controlTextDidChange(_ obj: Notification) {
        createButton.isEnabled = canSubmit
      }

      @objc private func parentChanged() {
        let idx = parentPopup.indexOfSelectedItem
        parentID = parentIDs.indices.contains(idx) ? parentIDs[idx] : nil
        createButton.isEnabled = canSubmit
      }

      @objc private func cancelTapped() { closeMacSheet(self) }

      @objc private func submit() {
        guard canSubmit else { return }
        if let created = w.createList(named: nameField.stringValue, parentID: parentID, icon: icon, color: color) {
          closeMacSheet(self)
          onCreated(created)
        }
      }
    }

    /// Hierarchical destination picker for moving a list and its entire subtree.
    final class MoveListSheet: NSViewController {
      private let w: TaskList
      private let list: CollectionRecord
      private var destination: String?
      private let listStack = NSStackView()
      private let moveButton = NSButton()

      init(w: TaskList, list: CollectionRecord) {
        self.w = w
        self.list = list
        self.destination = list.parentID
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic MoveListSheet") }

      override func loadView() {
        let root = DesktopSurface(HaruColors.surfaceBase)
        preferredContentSize = CGSize(width: 340, height: 390)
        root.frame = NSRect(origin: .zero, size: preferredContentSize)
        view = root

        let outer = NSStackView()
        outer.orientation = .vertical
        outer.alignment = .leading
        outer.spacing = 14
        outer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(outer)
        NSLayoutConstraint.activate([
          outer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
          outer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
          outer.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
          outer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
        ])

        let heading = NSTextField(labelWithString: String(localized: "Move “\(list.name)”"))
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        heading.textColor = HaruColors.textPrimary
        outer.addArrangedSubview(heading)

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let doc = BoardFlipped()
        doc.translatesAutoresizingMaskIntoConstraints = false
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 2
        listStack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(listStack)
        NSLayoutConstraint.activate([
          listStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
          listStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
          listStack.topAnchor.constraint(equalTo: doc.topAnchor),
          listStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
        scroll.documentView = doc
        outer.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 260).isActive = true
        doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true

        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.spacing = 8
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let cancelBtn = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancelTapped))
        cancelBtn.bezelStyle = .rounded
        cancelBtn.keyEquivalent = "\u{1b}"
        moveButton.title = String(localized: "Move")
        moveButton.bezelStyle = .rounded
        moveButton.bezelColor = HaruColors.primaryAction
        moveButton.contentTintColor = HaruColors.onPrimaryAction
        moveButton.keyEquivalent = "\r"
        moveButton.target = self
        moveButton.action = #selector(confirmMove)
        footer.addArrangedSubview(spacer)
        footer.addArrangedSubview(cancelBtn)
        footer.addArrangedSubview(moveButton)
        outer.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true

        reloadRows()
      }

      override func cancelOperation(_ sender: Any?) { closeMacSheet(self) }

      private func reloadRows() {
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        addRow(id: nil, title: String(localized: "Top level (Root)"), icon: "tray", color: HaruColors.textSecondary, depth: 0, enabled: true)
        for option in w.catalog.flattenedLists() {
          let enabled = w.catalog.canMoveList(list.id, to: option.list.id)
          addRow(
            id: option.list.id,
            title: option.list.name,
            icon: option.list.listIconName,
            color: option.list.listTintColor,
            depth: option.depth + 1,
            enabled: enabled
          )
        }
        moveButton.isEnabled = destination != list.parentID && w.catalog.canMoveList(list.id, to: destination)
      }

      private func addRow(id: String?, title: String, icon: String, color: NSColor, depth: Int, enabled: Bool) {
        let selected = destination == id
        let btn = BoardButton(title, symbol: icon) { [weak self] in
          guard enabled else { return }
          self?.destination = id
          self?.reloadRows()
        }
        btn.isEnabled = enabled
        btn.font = .systemFont(ofSize: 13, weight: selected ? .semibold : .regular)
        btn.contentTintColor = enabled ? color : HaruColors.secondaryTone(opacity: 0.45)
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 6
        btn.layer?.backgroundColor = selected ? Kind.tasks.tint.withAlphaComponent(0.12).cgColor : nil

        let container = NSStackView()
        container.orientation = .horizontal
        container.edgeInsets = NSEdgeInsets(top: 0, left: CGFloat(depth) * 14, bottom: 0, right: 0)
        container.addArrangedSubview(btn)
        if selected {
          let check = NSImageView()
          check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
          check.contentTintColor = Kind.tasks.tint
          container.addArrangedSubview(check)
        }
        listStack.addArrangedSubview(container)
        container.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 28).isActive = true
      }

      @objc private func cancelTapped() { closeMacSheet(self) }

      @objc private func confirmMove() {
        if w.moveList(list, to: destination) {
          closeMacSheet(self)
        }
      }
    }

    /// Sheet for picking a list's icon and color.
    final class ListAppearanceSheet: NSViewController {
      private let w: TaskList
      private let list: CollectionRecord
      private var icon: String?
      private var color: String?
      private let previewIcon = NSImageView()
      private var iconGrid: MacIconPickerGrid?

      init(w: TaskList, list: CollectionRecord) {
        self.w = w
        self.list = list
        self.icon = list.icon
        self.color = list.color
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic ListAppearanceSheet") }

      override func loadView() {
        let root = DesktopSurface(HaruColors.surfaceBase)
        preferredContentSize = CGSize(width: 340, height: 380)
        root.frame = NSRect(origin: .zero, size: preferredContentSize)
        view = root

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
          stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
          stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
          stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
          stack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -20),
        ])

        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 10
        previewIcon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        previewIcon.heightAnchor.constraint(equalToConstant: 20).isActive = true
        let titleLbl = NSTextField(labelWithString: list.name)
        titleLbl.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLbl.textColor = HaruColors.textPrimary
        titleLbl.lineBreakMode = .byTruncatingTail
        header.addArrangedSubview(previewIcon)
        header.addArrangedSubview(titleLbl)
        stack.addArrangedSubview(header)

        let colorGrid = MacColorPickerGrid(selectedColor: color) { [weak self] chosen in
          self?.color = chosen
          self?.iconGrid?.selectedColor = chosen
          self?.updatePreview()
        }
        stack.addArrangedSubview(colorGrid)
        colorGrid.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let iGrid = MacIconPickerGrid(selectedIcon: icon, selectedColor: color) { [weak self] chosen in
          self?.icon = chosen
          self?.updatePreview()
        }
        iconGrid = iGrid
        stack.addArrangedSubview(iGrid)
        iGrid.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.spacing = 8
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let cancelBtn = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancelTapped))
        cancelBtn.bezelStyle = .rounded
        cancelBtn.keyEquivalent = "\u{1b}"
        let saveBtn = NSButton(title: String(localized: "Save"), target: self, action: #selector(saveTapped))
        saveBtn.bezelStyle = .rounded
        saveBtn.bezelColor = HaruColors.primaryAction
        saveBtn.contentTintColor = HaruColors.onPrimaryAction
        saveBtn.keyEquivalent = "\r"
        footer.addArrangedSubview(spacer)
        footer.addArrangedSubview(cancelBtn)
        footer.addArrangedSubview(saveBtn)
        stack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        updatePreview()
      }

      override func cancelOperation(_ sender: Any?) { closeMacSheet(self) }

      private func updatePreview() {
        previewIcon.image = NSImage(
          systemSymbolName: ListAppearancePalette.resolvedSymbol(for: icon),
          accessibilityDescription: nil
        )
        previewIcon.contentTintColor = ListAppearancePalette.color(for: color)
      }

      @objc private func cancelTapped() { closeMacSheet(self) }

      @objc private func saveTapped() {
        if w.updateListAppearance(list, icon: icon, color: color) {
          closeMacSheet(self)
        }
      }
    }

    /// Confirmation sheet for archiving or deleting a parent list that contains active sublists.
    final class ListSubtreeDispositionSheet: NSViewController {
      private let w: TaskList
      private let list: CollectionRecord
      private var disposition = "subtree"
      private let subtreeRadio = NSButton(radioButtonWithTitle: String(localized: "Move list and all its contents to Trash"), target: nil, action: nil)
      private let promoteRadio = NSButton(radioButtonWithTitle: String(localized: "Move list and its direct tasks to Trash, keeping sublists"), target: nil, action: nil)

      init(w: TaskList, list: CollectionRecord) {
        self.w = w
        self.list = list
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic ListSubtreeDispositionSheet") }

      override func loadView() {
        let root = DesktopSurface(HaruColors.surfaceBase)
        preferredContentSize = CGSize(width: 400, height: 220)
        root.frame = NSRect(origin: .zero, size: preferredContentSize)
        view = root

        let descendantCount = w.catalog.listDescendantIDs(of: list.id).count
        let ids = w.catalog.listSubtreeIDs(of: list.id)
        let taskCount = w.items.filter { !$0.trashed && $0.collectionID.map(ids.contains) == true }.count

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
          stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
          stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
          stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
          stack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -20),
        ])

        let heading = NSTextField(labelWithString: String(localized: "Move \(list.name) to Trash?"))
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        heading.textColor = HaruColors.textPrimary
        stack.addArrangedSubview(heading)

        let body = NSTextField(wrappingLabelWithString: String(
          localized: "This list contains \(descendantCount) \(descendantCount == 1 ? "sublist" : "sublists") and \(taskCount) \(taskCount == 1 ? "task" : "tasks")."
        ))
        body.font = HaruTypography.body
        body.textColor = HaruColors.textSecondary
        stack.addArrangedSubview(body)

        subtreeRadio.state = .on
        subtreeRadio.target = self
        subtreeRadio.action = #selector(radioChanged(_:))
        promoteRadio.state = .off
        promoteRadio.target = self
        promoteRadio.action = #selector(radioChanged(_:))
        stack.addArrangedSubview(subtreeRadio)
        stack.addArrangedSubview(promoteRadio)

        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.spacing = 8
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let cancelBtn = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancelTapped))
        cancelBtn.bezelStyle = .rounded
        cancelBtn.keyEquivalent = "\u{1b}"
        let deleteBtn = NSButton(title: String(localized: "Move to Trash"), target: self, action: #selector(deleteTapped))
        deleteBtn.bezelStyle = .rounded
        deleteBtn.bezelColor = HaruColors.destructive
        deleteBtn.contentTintColor = HaruColors.onPrimaryAction
        deleteBtn.keyEquivalent = "\r"
        footer.addArrangedSubview(spacer)
        footer.addArrangedSubview(cancelBtn)
        footer.addArrangedSubview(deleteBtn)
        stack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      }

      override func cancelOperation(_ sender: Any?) { closeMacSheet(self) }

      @objc private func radioChanged(_ sender: NSButton) {
        disposition = (sender === subtreeRadio) ? "subtree" : "promoteChildren"
        subtreeRadio.state = disposition == "subtree" ? .on : .off
        promoteRadio.state = disposition == "promoteChildren" ? .on : .off
      }

      @objc private func cancelTapped() { closeMacSheet(self) }

      @objc private func deleteTapped() {
        _ = w.deleteProject(list, disposition: disposition)
        closeMacSheet(self)
      }
    }

    /// Dedicated List Settings sheet holding behavioral configuration (Task naming, Workflow, Execution order, Recurrence, Rules).
    final class ListSettingsSheet: NSViewController, NSTextFieldDelegate {
      private let w: TaskList
      private let list: CollectionRecord
      private var plan: ProjectPlan
      private var sequential: Bool
      private var identifiersEnabled: Bool
      private var prefix: String
      private var showIdentifiers: Bool
      private var identifierError: String?
      private var inheritIdentifiers: Bool
      private var inheritWorkflow: Bool
      private var inheritSequential: Bool
      private var inheritRules: Bool

      private let bodyStack = NSStackView()
      private var prefixField: NSTextField?

      init(w: TaskList, list: CollectionRecord) {
        self.w = w
        self.list = list
        var initialPlan = list.planning ?? ProjectPlan()
        if list.planning == nil {
          initialPlan.workflowEnabled = false
          initialPlan.workflowScheme = nil
        }
        self.plan = initialPlan
        self.sequential = list.sequential == true
        let words = list.name.uppercased().split { !$0.isASCII || !$0.isLetter }
        let suggestion = words.count > 1 ? String(words.compactMap(\.first).prefix(5))
          : String(words.first?.prefix(3) ?? "")
        self.prefix = list.identifierPrefixes?.first ?? (suggestion.isEmpty ? "TASK" : suggestion)
        self.identifiersEnabled = list.identifierPrefixes != nil && list.identifiersDisabled != true
        self.showIdentifiers = list.showIdentifiers ?? (list.identifierPrefixes == nil)
        let inherit = list.inheritSettings
        self.inheritIdentifiers = inherit?.identifiers == true
        self.inheritWorkflow = inherit?.workflow == true
        self.inheritSequential = inherit?.sequential == true
        self.inheritRules = inherit?.rules == true
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic ListSettingsSheet") }

      private var parentList: CollectionRecord? {
        list.parentID.flatMap { w.catalog.activeGroup($0) }
      }

      private func inheritedSource(for setting: Catalog.InheritableListSetting) -> CollectionRecord? {
        list.parentID.flatMap { w.catalog.effectiveProject(for: $0, setting: setting) } ?? parentList
      }

      private func currentInheritance() -> ListInheritance? {
        guard parentList != nil else { return nil }
        let value = ListInheritance(
          identifiers: inheritIdentifiers ? true : nil,
          workflow: inheritWorkflow ? true : nil,
          sequential: inheritSequential ? true : nil,
          rules: inheritRules ? true : nil
        )
        return value.isEmpty ? nil : value
      }

      private func saveIdentifiers() -> Bool {
        guard var latest = w.catalog.activeGroup(list.id) else { return false }
        latest.inheritSettings = currentInheritance()
        if !(parentList != nil && inheritIdentifiers) {
          if identifiersEnabled {
            let normalized = prefix.uppercased()
            prefix = normalized
            guard normalized.range(of: #"^[A-Z][A-Z0-9]{0,9}$"#, options: .regularExpression) != nil else {
              identifierError = String(localized: "Use 1–10 letters or digits, starting with a letter.")
              rebuildSections()
              return false
            }
            latest.identifierPrefixes = [normalized] + (latest.identifierPrefixes ?? []).filter { $0 != normalized }
            latest.identifiersDisabled = nil
            latest.showIdentifiers = showIdentifiers
          } else if latest.identifierPrefixes != nil {
            latest.identifiersDisabled = true
          }
        }
        if latest == w.catalog.activeGroup(list.id) { return true }
        guard w.saveGroup(latest) else {
          identifierError = w.error ?? String(localized: "Could not save task identifiers.")
          rebuildSections()
          return false
        }
        identifierError = nil
        return true
      }

      private func persist() {
        guard var latest = w.catalog.activeGroup(list.id) else { return }
        latest.planning = plan
        latest.sequential = sequential ? true : nil
        latest.inheritSettings = currentInheritance()
        _ = w.saveGroup(latest)
      }

      private func affectedTasksForWorkflowChange() -> (incomplete: Int, completed: Int, canceled: Int, total: Int) {
        let tasks = w.items.filter { !$0.trashed && $0.collectionID == list.id }
        var incomplete = 0
        var completed = 0
        var canceled = 0
        for task in tasks {
          if task.completed != nil { completed += 1 }
          else if task.canceled != nil { canceled += 1 }
          else { incomplete += 1 }
        }
        return (incomplete, completed, canceled, tasks.count)
      }

      private func applyWorkflowToggle(enabled: Bool) {
        plan.workflowEnabled = enabled
        plan.workflowScheme = enabled ? (plan.workflowScheme ?? "development") : nil
        if enabled && plan.stages.isEmpty {
          plan.stages = Stage.standard
        }
        persist()
        rebuildSections()
      }

      private func confirmWorkflowToggle(to next: Bool) {
        let counts = affectedTasksForWorkflowChange()
        guard counts.total > 0 else { applyWorkflowToggle(enabled: next); return }
        let alert = NSAlert()
        alert.messageText = next
          ? String(localized: "Enable workflow scheme?")
          : String(localized: "Disable workflow scheme?")
        if next {
          let defaultOpen = (plan.stages.first { $0.category == "ready" } ?? Stage.standard[1]).name
          let defaultDone = (plan.stages.first { $0.category == "done" } ?? Stage.standard[5]).name
          alert.informativeText = String(localized: "\(counts.incomplete) incomplete tasks → \(defaultOpen)\n\(counts.completed) completed tasks → \(defaultDone)\n\nTask IDs, deadlines, subtasks, and completion history are preserved.")
        } else {
          let canceledNote = counts.canceled > 0
            ? String(localized: "\n\(counts.canceled) canceled tasks remain canceled without workflow status.")
            : ""
          alert.informativeText = String(localized: "\(counts.incomplete) open tasks → Incomplete\n\(counts.completed) completed tasks → Complete\(canceledNote)\n\nTask IDs, deadlines, subtasks, and completion history are preserved.")
        }
        alert.addButton(withTitle: next ? String(localized: "Enable workflow") : String(localized: "Disable workflow"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
          if resp == .alertFirstButtonReturn {
            self?.applyWorkflowToggle(enabled: next)
          } else {
            self?.rebuildSections()
          }
        }
        if let window = view.window {
          alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
          finish(alert.runModal())
        }
      }

      override func loadView() {
        let root = DesktopSurface(HaruColors.surfaceBase)
        preferredContentSize = CGSize(width: 440, height: 500)
        root.frame = NSRect(origin: .zero, size: preferredContentSize)
        view = root

        let outer = NSStackView()
        outer.orientation = .vertical
        outer.alignment = .leading
        outer.spacing = 0
        outer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(outer)
        NSLayoutConstraint.activate([
          outer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
          outer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
          outer.topAnchor.constraint(equalTo: root.topAnchor),
          outer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 14, right: 18)
        let titles = NSStackView()
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 2
        let h1 = NSTextField(labelWithString: String(localized: "List settings"))
        h1.font = .systemFont(ofSize: 16, weight: .semibold)
        h1.textColor = HaruColors.textPrimary
        let sub = NSTextField(labelWithString: list.name)
        sub.font = HaruTypography.supporting
        sub.textColor = HaruColors.textSecondary
        titles.addArrangedSubview(h1)
        titles.addArrangedSubview(sub)
        if let created = list.created {
          let createdLbl = NSTextField(labelWithString: String(localized: "Created \(created.formatted(date: .abbreviated, time: .omitted))"))
          createdLbl.font = HaruTypography.supporting
          createdLbl.textColor = HaruColors.textTertiary
          titles.addArrangedSubview(createdLbl)
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let doneBtn = NSButton(title: String(localized: "Done"), target: self, action: #selector(doneTapped))
        doneBtn.bezelStyle = .rounded
        doneBtn.bezelColor = HaruColors.primaryAction
        doneBtn.contentTintColor = HaruColors.onPrimaryAction
        doneBtn.controlSize = .small
        header.addArrangedSubview(titles)
        header.addArrangedSubview(spacer)
        header.addArrangedSubview(doneBtn)
        outer.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true

        let sep = NSBox()
        sep.boxType = .separator
        outer.addArrangedSubview(sep)
        sep.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let doc = BoardFlipped()
        doc.translatesAutoresizingMaskIntoConstraints = false
        bodyStack.orientation = .vertical
        bodyStack.alignment = .leading
        bodyStack.spacing = 18
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(bodyStack)
        NSLayoutConstraint.activate([
          bodyStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 18),
          bodyStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -18),
          bodyStack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 16),
          bodyStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -18),
        ])
        scroll.documentView = doc
        outer.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true
        doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true

        rebuildSections()
      }

      override func cancelOperation(_ sender: Any?) { doneTapped() }

      @objc private func doneTapped() {
        if saveIdentifiers() { closeMacSheet(self) }
      }

      func controlTextDidChange(_ obj: Notification) {
        if let tf = obj.object as? NSTextField, tf === prefixField {
          prefix = tf.stringValue.uppercased()
          tf.stringValue = prefix
        }
      }

      private func makeSection(_ title: String, subtitle: String, content: [NSView]) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        let h = NSTextField(labelWithString: title)
        h.font = .systemFont(ofSize: 13, weight: .semibold)
        h.textColor = HaruColors.textPrimary
        let s = NSTextField(wrappingLabelWithString: subtitle)
        s.font = HaruTypography.supporting
        s.textColor = HaruColors.textSecondary
        stack.addArrangedSubview(h)
        stack.addArrangedSubview(s)
        for v in content {
          stack.addArrangedSubview(v)
          if v is NSStackView { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        }
        return stack
      }

      private func makeCheckbox(_ title: String, on: Bool, enabled: Bool = true, onToggle: @escaping (Bool) -> Void) -> NSButton {
        let btn = SettingsCheckbox(title: title, on: on, onToggle: onToggle)
        btn.isEnabled = enabled
        return btn
      }

      private func rebuildSections() {
        bodyStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        prefixField = nil

        // 1. Task naming
        var namingViews = [NSView]()
        if let parent = parentList {
          namingViews.append(makeCheckbox(String(localized: "Inherit from \(parent.name)"), on: inheritIdentifiers) { [weak self] on in
            self?.inheritIdentifiers = on
            self?.rebuildSections()
          })
        }
        if let parent = parentList, inheritIdentifiers {
          let source = inheritedSource(for: .identifiers) ?? parent
          let msg: String
          if source.identifiersDisabled != true, let p = source.identifierPrefixes?.first {
            msg = "Using \(p)-1, \(p)-2, \(p)-3 from \(source.name)\(source.showIdentifiers == true ? "" : " (hidden in lists)")"
          } else {
            msg = String(localized: "Task identifiers are off in \(source.name).")
          }
          let lbl = NSTextField(wrappingLabelWithString: msg)
          lbl.font = HaruTypography.supporting
          lbl.textColor = HaruColors.textSecondary
          namingViews.append(lbl)
        } else {
          namingViews.append(makeCheckbox(String(localized: "Enable task identifiers"), on: identifiersEnabled) { [weak self] on in
            self?.identifiersEnabled = on
            self?.rebuildSections()
          })
          if identifiersEnabled {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            let lbl = NSTextField(labelWithString: String(localized: "Prefix"))
            lbl.font = HaruTypography.compactControl
            let tf = NSTextField(string: prefix)
            tf.bezelStyle = .roundedBezel
            tf.font = HaruTypography.input
            tf.delegate = self
            tf.widthAnchor.constraint(equalToConstant: 96).isActive = true
            prefixField = tf
            let preview = NSTextField(labelWithString: prefix.isEmpty ? "" : "\(prefix)-1, \(prefix)-2, \(prefix)-3")
            preview.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
            preview.textColor = HaruColors.textSecondary
            row.addArrangedSubview(lbl)
            row.addArrangedSubview(tf)
            row.addArrangedSubview(preview)
            namingViews.append(row)
          }
          namingViews.append(makeCheckbox(
            String(localized: "Show task IDs in lists and boards"),
            on: identifiersEnabled && showIdentifiers,
            enabled: identifiersEnabled
          ) { [weak self] on in
            self?.showIdentifiers = on
          })
        }
        if let identifierError {
          let err = NSTextField(wrappingLabelWithString: identifierError)
          err.font = HaruTypography.supporting
          err.textColor = HaruColors.validationError
          namingViews.append(err)
        }
        let namingSec = makeSection(
          String(localized: "Task naming"),
          subtitle: String(localized: "Give tasks a prefix and number, like ABC-123."),
          content: namingViews
        )
        bodyStack.addArrangedSubview(namingSec)
        namingSec.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        // 2. Workflow scheme
        var workflowViews = [NSView]()
        if let parent = parentList {
          workflowViews.append(makeCheckbox(String(localized: "Inherit from \(parent.name)"), on: inheritWorkflow) { [weak self] on in
            self?.inheritWorkflow = on
            self?.persist()
            self?.rebuildSections()
          })
        }
        if let parent = parentList, inheritWorkflow {
          let source = inheritedSource(for: .workflow) ?? parent
          let msg: String
          if let stages = w.catalog.effectiveWorkflowStages(for: source.id) {
            msg = String(localized: "\(stages.filter { !$0.hidden }.count) visible stages from \(source.name)")
          } else {
            msg = String(localized: "None (from \(source.name)) — Clicking a task circle toggles completion.")
          }
          let lbl = NSTextField(wrappingLabelWithString: msg)
          lbl.font = HaruTypography.supporting
          lbl.textColor = HaruColors.textSecondary
          workflowViews.append(lbl)
        } else {
          let seg = SettingsSegmented(
            labels: [String(localized: "None"), String(localized: "Workflow")],
            selected: plan.hasWorkflow ? 1 : 0
          ) { [weak self] idx in
            guard let self else { return }
            let next = idx == 1
            guard next != self.plan.hasWorkflow else { return }
            self.confirmWorkflowToggle(to: next)
          }
          workflowViews.append(seg)
          if plan.hasWorkflow {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            let info = NSTextField(wrappingLabelWithString: String(localized: "\(plan.stages.filter { !$0.hidden }.count) visible stages — Clicking a task circle opens the status picker."))
            info.font = HaruTypography.supporting
            info.textColor = HaruColors.textSecondary
            let btn = BoardButton(String(localized: "Configure stages…")) { [weak self] in
              self?.openWorkflowEditor()
            }
            btn.bezelStyle = .rounded
            btn.isBordered = true
            btn.controlSize = .small
            row.addArrangedSubview(info)
            row.addArrangedSubview(btn)
            workflowViews.append(row)
          } else {
            let info = NSTextField(wrappingLabelWithString: String(localized: "Incomplete · Complete — Clicking a task circle toggles completion."))
            info.font = HaruTypography.supporting
            info.textColor = HaruColors.textSecondary
            workflowViews.append(info)
          }
        }
        let wfSec = makeSection(
          String(localized: "Workflow scheme"),
          subtitle: String(localized: "Controls the lifecycle of tasks in this list."),
          content: workflowViews
        )
        bodyStack.addArrangedSubview(wfSec)
        wfSec.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        // 3. Execution order
        var orderViews = [NSView]()
        if let parent = parentList {
          orderViews.append(makeCheckbox(String(localized: "Inherit from \(parent.name)"), on: inheritSequential) { [weak self] on in
            self?.inheritSequential = on
            self?.persist()
            self?.rebuildSections()
          })
        }
        if let parent = parentList, inheritSequential {
          let source = inheritedSource(for: .sequential) ?? parent
          let lbl = NSTextField(wrappingLabelWithString: "\(source.sequential == true ? "Sequential" : "Parallel") (from \(source.name))")
          lbl.font = HaruTypography.supporting
          lbl.textColor = HaruColors.textSecondary
          orderViews.append(lbl)
        } else {
          let seg = SettingsSegmented(
            labels: [String(localized: "Parallel"), String(localized: "Sequential")],
            selected: sequential ? 1 : 0
          ) { [weak self] idx in
            self?.sequential = idx == 1
            self?.persist()
          }
          orderViews.append(seg)
        }
        let orderSec = makeSection(
          String(localized: "Execution order"),
          subtitle: String(localized: "Sequential mode makes only the first incomplete task available at a time."),
          content: orderViews
        )
        bodyStack.addArrangedSubview(orderSec)
        orderSec.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        // 4. Recurrence
        let recRow = NSStackView()
        recRow.orientation = .horizontal
        recRow.alignment = .centerY
        let recStatus = NSTextField(labelWithString: list.recurrence != nil ? String(localized: "Repeating") : String(localized: "Off"))
        recStatus.font = HaruTypography.compactControl
        recStatus.textColor = list.recurrence != nil ? HaruColors.textPrimary : HaruColors.textSecondary
        let recSpacer = NSView()
        recSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let recBtn = BoardButton(list.recurrence != nil ? String(localized: "Edit recurrence…") : String(localized: "Set up recurrence…")) { [weak self] in
          guard let self, self.saveIdentifiers() else { return }
          let target = self.w.catalog.activeGroup(self.list.id) ?? self.list
          closeMacSheet(self)
          self.w.repeatProject = target
        }
        recBtn.bezelStyle = .rounded
        recBtn.isBordered = true
        recBtn.controlSize = .small
        recRow.addArrangedSubview(recStatus)
        recRow.addArrangedSubview(recSpacer)
        recRow.addArrangedSubview(recBtn)
        let recSec = makeSection(
          String(localized: "Recurrence"),
          subtitle: String(localized: "Repeat this list and reset its tasks on a schedule."),
          content: [recRow]
        )
        bodyStack.addArrangedSubview(recSec)
        recSec.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        // 5. Rules
        var ruleViews = [NSView]()
        if let parent = parentList {
          ruleViews.append(makeCheckbox(String(localized: "Inherit from \(parent.name)"), on: inheritRules) { [weak self] on in
            self?.inheritRules = on
            self?.persist()
            self?.rebuildSections()
          })
        }
        if let parent = parentList, inheritRules {
          let source = inheritedSource(for: .rules) ?? parent
          let ip = source.planning ?? ProjectPlan()
          let scaleLabel =
            ip.scale == "Fibonacci"
            ? String(localized: "Fibonacci (1–13)")
            : String(localized: "Linear (1–5)")
          let leadLabel =
            (ip.deadlineLead ?? 0) == 0
            ? String(localized: "Off")
            : String(localized: "\(ip.deadlineLead ?? 0)d")
          let summary = [
            String(localized: "Using rules from \(source.name):"),
            String(
              localized:
                "• Focus timer on In progress: \(ip.startFocus ? String(localized: "On") : String(localized: "Off"))"
            ),
            String(
              localized:
                "• Move to Todo when unblocked: \(ip.readyOnUnblock ? String(localized: "On") : String(localized: "Off"))"
            ),
            String(localized: "• Estimate scale: \(scaleLabel) · Deadline lead: \(leadLabel)"),
          ].joined(separator: "\n")
          let lbl = NSTextField(wrappingLabelWithString: summary)
          lbl.font = HaruTypography.supporting
          lbl.textColor = HaruColors.textSecondary
          ruleViews.append(lbl)
          let inheritedRules = ip.automations ?? []
          if !inheritedRules.isEmpty {
            let editor = ProjectRulesEditor(
              stages: ip.stages,
              rules: inheritedRules,
              isEditable: false
            ) { _ in }
            ruleViews.append(editor)
          }
        } else {
          ruleViews.append(makeCheckbox(String(localized: "Start focus timer when entering In progress"), on: plan.startFocus) { [weak self] on in
            self?.plan.startFocus = on
            self?.persist()
          })
          ruleViews.append(makeCheckbox(String(localized: "Move task to Todo when blockers finish"), on: plan.readyOnUnblock) { [weak self] on in
            self?.plan.readyOnUnblock = on
            self?.persist()
          })
          let scaleRow = NSStackView()
          scaleRow.orientation = .horizontal
          let scaleLbl = NSTextField(labelWithString: String(localized: "Estimate scale"))
          scaleLbl.font = HaruTypography.compactControl
          let scaleSpacer = NSView()
          scaleSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
          let scalePopup = HaruBoardPopup()
          scalePopup.options = [
            String(localized: "Linear (1–5)"),
            String(localized: "Fibonacci (1–13)"),
          ]
          scalePopup.selection = plan.scale == "Fibonacci" ? 1 : 0
          scalePopup.onChange = { [weak self] idx in
            self?.plan.scale = idx == 1 ? "Fibonacci" : nil
            self?.persist()
          }
          scalePopup.widthAnchor.constraint(equalToConstant: 148).isActive = true
          scaleRow.addArrangedSubview(scaleLbl)
          scaleRow.addArrangedSubview(scaleSpacer)
          scaleRow.addArrangedSubview(scalePopup)
          ruleViews.append(scaleRow)

          let leadRow = NSStackView()
          leadRow.orientation = .horizontal
          let leadLbl = NSTextField(labelWithString: String(localized: "Deadline lead in Today"))
          leadLbl.font = HaruTypography.compactControl
          let leadSpacer = NSView()
          leadSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
          let leadPopup = HaruBoardPopup()
          leadPopup.options = (0...7).map {
            $0 == 0 ? String(localized: "Off") : String(localized: "\($0)d")
          }
          leadPopup.selection = min(7, max(0, plan.deadlineLead ?? 0))
          leadPopup.onChange = { [weak self] idx in
            self?.plan.deadlineLead = idx == 0 ? nil : idx
            self?.persist()
          }
          leadPopup.widthAnchor.constraint(equalToConstant: 96).isActive = true
          leadRow.addArrangedSubview(leadLbl)
          leadRow.addArrangedSubview(leadSpacer)
          leadRow.addArrangedSubview(leadPopup)
          ruleViews.append(leadRow)

          let rulesEditor = ProjectRulesEditor(
            stages: plan.stages,
            rules: plan.automations ?? [],
            isEditable: true
          ) { [weak self] rules in
            self?.plan.automations = rules.isEmpty ? nil : rules
            self?.persist()
          }
          ruleViews.append(rulesEditor)
        }
        let ruleSec = makeSection(
          String(localized: "Rules"),
          subtitle: String(localized: "List-specific automation and planning behavior."),
          content: ruleViews
        )
        bodyStack.addArrangedSubview(ruleSec)
        ruleSec.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
      }

      private func openWorkflowEditor() {
        let editor = MacWorkflowEditorSheet(stages: plan.stages) { [weak self] updated in
          self?.plan.stages = updated
          self?.persist()
          self?.rebuildSections()
        }
        presentAsSheet(editor)
      }
    }

    private final class SettingsCheckbox: NSButton {
      private let onToggle: (Bool) -> Void
      init(title: String, on: Bool, onToggle: @escaping (Bool) -> Void) {
        self.onToggle = onToggle
        super.init(frame: .zero)
        setButtonType(.switch)
        self.title = title
        font = HaruTypography.compactControl
        state = on ? .on : .off
        target = self
        action = #selector(toggled)
      }
      required init?(coder: NSCoder) { fatalError("Programmatic SettingsCheckbox") }
      @objc private func toggled() { onToggle(state == .on) }
    }

    private final class SettingsSegmented: NSSegmentedControl {
      private let onChange: (Int) -> Void
      init(labels: [String], selected: Int, onChange: @escaping (Int) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        segmentCount = labels.count
        trackingMode = .selectOne
        for (i, label) in labels.enumerated() { setLabel(label, forSegment: i) }
        selectedSegment = selected
        target = self
        action = #selector(changed)
      }
      required init?(coder: NSCoder) { fatalError("Programmatic SettingsSegmented") }
      @objc private func changed() { onChange(selectedSegment) }
    }

    private final class MacWorkflowEditorSheet: NSViewController {
      private var stages: [Stage]
      private let onSave: ([Stage]) -> Void
      private let rowsStack = NSStackView()
      private var nameFields: [NSTextField] = []
      private var hideChecks: [NSButton] = []

      init(stages: [Stage], onSave: @escaping ([Stage]) -> Void) {
        self.stages = stages
        self.onSave = onSave
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic MacWorkflowEditorSheet") }

      override func loadView() {
        let root = DesktopSurface(HaruColors.surfaceBase)
        preferredContentSize = CGSize(width: 380, height: 380)
        root.frame = NSRect(origin: .zero, size: preferredContentSize)
        view = root

        let outer = NSStackView()
        outer.orientation = .vertical
        outer.alignment = .leading
        outer.spacing = 12
        outer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(outer)
        NSLayoutConstraint.activate([
          outer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
          outer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
          outer.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
          outer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
        ])

        let header = NSStackView()
        header.orientation = .horizontal
        let titleLbl = NSTextField(labelWithString: String(localized: "Workflow stages"))
        titleLbl.font = .systemFont(ofSize: 15, weight: .semibold)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let doneBtn = NSButton(title: String(localized: "Done"), target: self, action: #selector(doneTapped))
        doneBtn.bezelStyle = .rounded
        doneBtn.bezelColor = HaruColors.primaryAction
        doneBtn.contentTintColor = HaruColors.onPrimaryAction
        doneBtn.controlSize = .small
        header.addArrangedSubview(titleLbl)
        header.addArrangedSubview(spacer)
        header.addArrangedSubview(doneBtn)
        outer.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        let doc = BoardFlipped()
        doc.translatesAutoresizingMaskIntoConstraints = false
        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 8
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(rowsStack)
        NSLayoutConstraint.activate([
          rowsStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
          rowsStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
          rowsStack.topAnchor.constraint(equalTo: doc.topAnchor),
          rowsStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
        scroll.documentView = doc
        outer.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 250).isActive = true
        doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true

        let addBtn = BoardButton(String(localized: "Add stage"), symbol: "plus") { [weak self] in
          guard let self else { return }
          self.syncInputs()
          self.stages.insert(
            Stage(name: "New stage", category: "started", color: "blue"),
            at: max(0, self.stages.count - 2)
          )
          self.reloadRows()
        }
        addBtn.contentTintColor = Kind.tasks.tint
        outer.addArrangedSubview(addBtn)

        reloadRows()
      }

      private func syncInputs() {
        for i in stages.indices {
          if i < nameFields.count { stages[i].name = nameFields[i].stringValue }
          if i < hideChecks.count { stages[i].hidden = hideChecks[i].state == .on }
        }
      }

      private func reloadRows() {
        rowsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        nameFields.removeAll()
        hideChecks.removeAll()
        for stage in stages {
          let row = NSStackView()
          row.orientation = .horizontal
          row.alignment = .centerY
          row.spacing = 8
          let tf = NSTextField(string: stage.name)
          tf.bezelStyle = .roundedBezel
          tf.font = HaruTypography.input
          let cat = NSTextField(labelWithString: stage.category.capitalized)
          cat.font = HaruTypography.supporting
          cat.textColor = HaruColors.textSecondary
          cat.widthAnchor.constraint(equalToConstant: 68).isActive = true
          let hide = NSButton(checkboxWithTitle: String(localized: "Hide"), target: nil, action: nil)
          hide.state = stage.hidden ? .on : .off
          hide.toolTip = String(localized: "Hide stage from board")
          row.addArrangedSubview(tf)
          row.addArrangedSubview(cat)
          row.addArrangedSubview(hide)
          rowsStack.addArrangedSubview(row)
          row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
          nameFields.append(tf)
          hideChecks.append(hide)
        }
      }

      @objc private func doneTapped() {
        syncInputs()
        onSave(stages)
        dismiss(nil)
      }
    }

  #else

    private func makeIOSColorRow(selected: String?, onSelect: @escaping (String?) -> Void) -> UIView {
      let scroll = UIScrollView()
      scroll.showsHorizontalScrollIndicator = false
      let row = UIStackView()
      row.axis = .horizontal
      row.spacing = 8
      row.translatesAutoresizingMaskIntoConstraints = false
      scroll.addSubview(row)
      NSLayoutConstraint.activate([
        row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
        row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
        row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
        row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
        row.heightAnchor.constraint(equalToConstant: 36),
        scroll.heightAnchor.constraint(equalToConstant: 36),
      ])
      let defBtn = UIButton(type: .system, primaryAction: UIAction(title: String(localized: "Default")) { _ in onSelect(nil) })
      row.addArrangedSubview(defBtn)
      for swatch in HaruPaletteColor.allCases {
        let btn = UIButton(type: .custom)
        btn.backgroundColor = swatch.color
        btn.layer.cornerRadius = 14
        btn.accessibilityLabel = swatch.localizedName
        if selected?.lowercased() == swatch.rawValue {
          btn.layer.borderWidth = 2.5
          btn.layer.borderColor = HaruColors.textPrimary.cgColor
        }
        btn.widthAnchor.constraint(equalToConstant: 28).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 28).isActive = true
        btn.addAction(UIAction { _ in onSelect(swatch.rawValue) }, for: .touchUpInside)
        row.addArrangedSubview(btn)
      }
      return scroll
    }

    private func makeIOSIconRow(selectedIcon: String?, selectedColor: String?, onSelect: @escaping (String?) -> Void) -> UIView {
      let scroll = UIScrollView()
      scroll.showsHorizontalScrollIndicator = false
      let row = UIStackView()
      row.axis = .horizontal
      row.spacing = 6
      row.translatesAutoresizingMaskIntoConstraints = false
      scroll.addSubview(row)
      NSLayoutConstraint.activate([
        row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
        row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
        row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
        row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
        row.heightAnchor.constraint(equalToConstant: 40),
        scroll.heightAnchor.constraint(equalToConstant: 40),
      ])
      let resolved = ListAppearancePalette.resolvedSymbol(for: selectedIcon)
      let tint = ListAppearancePalette.color(for: selectedColor)
      for opt in ListAppearancePalette.icons {
        let active = opt.symbol == resolved
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: opt.symbol)
        config.baseForegroundColor = active ? tint : HaruColors.textSecondary
        config.background.backgroundColor = active ? HaruColors.surfaceSelected : HaruColors.primaryTone(opacity: 0.04)
        config.background.cornerRadius = 8
        let btn = UIButton(configuration: config, primaryAction: UIAction { _ in
          onSelect(opt.symbol == ListAppearancePalette.defaultIcon ? nil : opt.symbol)
        })
        btn.accessibilityLabel = opt.name
        btn.widthAnchor.constraint(equalToConstant: 36).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 36).isActive = true
        row.addArrangedSubview(btn)
      }
      return scroll
    }

    final class NewListSheet: TaskFormController {
      private let w: TaskList
      private var parentID: String?
      private var name = ""
      private var icon: String?
      private var color: String?
      private let onCreated: (CollectionRecord) -> Void

      init(w: TaskList, initialParentID: String? = nil, onCreated: @escaping (CollectionRecord) -> Void) {
        self.w = w
        self.parentID = initialParentID
        self.onCreated = onCreated
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "New list")
      }

      required init?(coder: NSCoder) { fatalError("Programmatic NewListSheet") }

      override func viewDidLoad() {
        super.viewDidLoad()
        rebuild()
      }

      private func rebuild() {
        form.clear()
        form.label(String(localized: "New list"), heading: true)
        form.text(String(localized: "List name"), value: name) { [weak self] val in self?.name = val }

        let eligible = w.catalog.flattenedLists().filter { w.catalog.canCreateChildList(under: $0.list.id) }
        let titles = [String(localized: "No parent (Root)")] + eligible.map { String(repeating: "  ", count: $0.depth) + $0.list.name }
        let idx = parentID.flatMap { id in eligible.firstIndex { $0.list.id == id }.map { $0 + 1 } } ?? 0
        form.label(String(localized: "Inside"))
        form.choice(String(localized: "Inside"), titles, index: idx) { [weak self] i in
          self?.parentID = i == 0 ? nil : eligible[i - 1].list.id
        }

        form.label(String(localized: "Color"))
        form.append(makeIOSColorRow(selected: color) { [weak self] c in self?.color = c; self?.rebuild() })
        form.label(String(localized: "Icon"))
        form.append(makeIOSIconRow(selectedIcon: icon, selectedColor: color) { [weak self] i in self?.icon = i; self?.rebuild() })

        form.button(String(localized: "Create list"), primary: true) { [weak self] in
          guard let self else { return }
          let trimmed = self.name.trimmingCharacters(in: .whitespacesAndNewlines)
          guard !trimmed.isEmpty, self.w.catalog.canCreateChildList(under: self.parentID) else { return }
          if let created = self.w.createList(named: trimmed, parentID: self.parentID, icon: self.icon, color: self.color) {
            self.close()
            self.onCreated(created)
          }
        }
        form.button(String(localized: "Cancel")) { [weak self] in self?.close() }
      }
    }

    final class MoveListSheet: TaskFormController {
      private let w: TaskList
      private let list: CollectionRecord
      private var destination: String?

      init(w: TaskList, list: CollectionRecord) {
        self.w = w
        self.list = list
        self.destination = list.parentID
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic MoveListSheet") }

      override func viewDidLoad() {
        super.viewDidLoad()
        rebuild()
      }

      private func rebuild() {
        form.clear()
        form.label(String(localized: "Move “\(list.name)”"), heading: true)
        form.button(String(localized: "Top level (Root)"), destination == nil ? "checkmark.circle.fill" : "tray") { [weak self] in
          self?.destination = nil
          self?.rebuild()
        }
        for option in w.catalog.flattenedLists() {
          guard w.catalog.canMoveList(list.id, to: option.list.id) else { continue }
          let selected = destination == option.list.id
          let title = String(repeating: "  ", count: option.depth + 1) + option.list.name
          form.button(title, selected ? "checkmark.circle.fill" : option.list.listIconName) { [weak self] in
            self?.destination = option.list.id
            self?.rebuild()
          }
        }
        form.button(String(localized: "Move"), primary: true) { [weak self] in
          guard let self else { return }
          if self.destination != self.list.parentID, self.w.moveList(self.list, to: self.destination) {
            self.close()
          }
        }
        form.button(String(localized: "Cancel")) { [weak self] in self?.close() }
      }
    }

    final class ListAppearanceSheet: TaskFormController {
      private let w: TaskList
      private let list: CollectionRecord
      private var icon: String?
      private var color: String?

      init(w: TaskList, list: CollectionRecord) {
        self.w = w
        self.list = list
        self.icon = list.icon
        self.color = list.color
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic ListAppearanceSheet") }

      override func viewDidLoad() {
        super.viewDidLoad()
        rebuild()
      }

      private func rebuild() {
        form.clear()
        form.label(list.name, heading: true)
        form.label(String(localized: "Color"))
        form.append(makeIOSColorRow(selected: color) { [weak self] c in self?.color = c; self?.rebuild() })
        form.label(String(localized: "Icon"))
        form.append(makeIOSIconRow(selectedIcon: icon, selectedColor: color) { [weak self] i in self?.icon = i; self?.rebuild() })
        form.button(String(localized: "Save"), primary: true) { [weak self] in
          guard let self else { return }
          if self.w.updateListAppearance(self.list, icon: self.icon, color: self.color) {
            self.close()
          }
        }
        form.button(String(localized: "Cancel")) { [weak self] in self?.close() }
      }
    }

    final class ListSubtreeDispositionSheet: TaskFormController {
      private let w: TaskList
      private let list: CollectionRecord
      private var disposition = "subtree"

      init(w: TaskList, list: CollectionRecord) {
        self.w = w
        self.list = list
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic ListSubtreeDispositionSheet") }

      override func viewDidLoad() {
        super.viewDidLoad()
        rebuild()
      }

      private func rebuild() {
        form.clear()
        let descendantCount = w.catalog.listDescendantIDs(of: list.id).count
        let ids = w.catalog.listSubtreeIDs(of: list.id)
        let taskCount = w.items.filter { !$0.trashed && $0.collectionID.map(ids.contains) == true }.count

        form.label(String(localized: "Move \(list.name) to Trash?"), heading: true)
        form.label(String(localized: "This list contains \(descendantCount) \(descendantCount == 1 ? "sublist" : "sublists") and \(taskCount) \(taskCount == 1 ? "task" : "tasks")."))
        form.button(String(localized: "Move list and all its contents to Trash"), disposition == "subtree" ? "largecircle.fill.circle" : "circle") { [weak self] in
          self?.disposition = "subtree"
          self?.rebuild()
        }
        form.button(String(localized: "Move list and its direct tasks to Trash, keeping sublists"), disposition == "promoteChildren" ? "largecircle.fill.circle" : "circle") { [weak self] in
          self?.disposition = "promoteChildren"
          self?.rebuild()
        }
        form.button(String(localized: "Move to Trash"), primary: true) { [weak self] in
          guard let self else { return }
          _ = self.w.deleteProject(self.list, disposition: self.disposition)
          self.close()
        }
        form.button(String(localized: "Cancel")) { [weak self] in self?.close() }
      }
    }

    final class ListSettingsSheet: TaskFormController {
      private let w: TaskList
      private let list: CollectionRecord
      private var plan: ProjectPlan
      private var sequential: Bool
      private var identifiersEnabled: Bool
      private var prefix: String
      private var showIdentifiers: Bool
      private var identifierError: String?
      private var inheritRules: Bool

      init(w: TaskList, list: CollectionRecord) {
        self.w = w
        self.list = list
        var initialPlan = list.planning ?? ProjectPlan()
        if list.planning == nil {
          initialPlan.workflowEnabled = false
          initialPlan.workflowScheme = nil
        }
        self.plan = initialPlan
        self.sequential = list.sequential == true
        let words = list.name.uppercased().split { !$0.isASCII || !$0.isLetter }
        let suggestion = words.count > 1 ? String(words.compactMap(\.first).prefix(5))
          : String(words.first?.prefix(3) ?? "")
        self.prefix = list.identifierPrefixes?.first ?? (suggestion.isEmpty ? "TASK" : suggestion)
        self.identifiersEnabled = list.identifierPrefixes != nil && list.identifiersDisabled != true
        self.showIdentifiers = list.showIdentifiers ?? (list.identifierPrefixes == nil)
        self.inheritRules = list.inheritSettings?.rules == true
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "List settings")
      }

      required init?(coder: NSCoder) { fatalError("Programmatic ListSettingsSheet") }

      private var parentList: CollectionRecord? {
        list.parentID.flatMap { w.catalog.activeGroup($0) }
      }

      private func inheritedSource(for setting: Catalog.InheritableListSetting) -> CollectionRecord? {
        list.parentID.flatMap { w.catalog.effectiveProject(for: $0, setting: setting) } ?? parentList
      }

      private func applyInheritance(to record: inout CollectionRecord) {
        guard parentList != nil else { return }
        var inheritance = record.inheritSettings ?? ListInheritance()
        inheritance.rules = inheritRules ? true : nil
        record.inheritSettings = inheritance.isEmpty ? nil : inheritance
      }

      override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(
          barButtonSystemItem: .done,
          target: self,
          action: #selector(doneTapped)
        )
        rebuild()
      }

      @objc private func doneTapped() {
        if saveIdentifiers() { close() }
      }

      private func saveIdentifiers() -> Bool {
        guard var latest = w.catalog.activeGroup(list.id) else { return false }
        applyInheritance(to: &latest)
        if identifiersEnabled {
          let normalized = prefix.uppercased()
          prefix = normalized
          guard normalized.range(of: #"^[A-Z][A-Z0-9]{0,9}$"#, options: .regularExpression) != nil else {
            identifierError = String(localized: "Use 1–10 letters or digits, starting with a letter.")
            rebuild()
            return false
          }
          latest.identifierPrefixes = [normalized] + (latest.identifierPrefixes ?? []).filter { $0 != normalized }
          latest.identifiersDisabled = nil
          latest.showIdentifiers = showIdentifiers
        } else if latest.identifierPrefixes != nil {
          latest.identifiersDisabled = true
        }
        if latest == w.catalog.activeGroup(list.id) { return true }
        guard w.saveGroup(latest) else {
          identifierError = w.error ?? String(localized: "Could not save task identifiers.")
          rebuild()
          return false
        }
        return true
      }

      private func persist() {
        guard var latest = w.catalog.activeGroup(list.id) else { return }
        latest.planning = plan
        latest.sequential = sequential ? true : nil
        applyInheritance(to: &latest)
        _ = w.saveGroup(latest)
      }

      private func rebuild() {
        form.clear()
        form.label(list.name, heading: true)

        form.label(String(localized: "Task naming"), heading: true)
        form.button(String(localized: "Enable task identifiers"), identifiersEnabled ? "checkmark.circle.fill" : "circle") { [weak self] in
          self?.identifiersEnabled.toggle()
          self?.rebuild()
        }
        if identifiersEnabled {
          form.text(String(localized: "Prefix"), value: prefix) { [weak self] val in
            self?.prefix = val.uppercased()
          }
          form.button(String(localized: "Show task IDs in lists and boards"), showIdentifiers ? "checkmark.circle.fill" : "circle") { [weak self] in
            self?.showIdentifiers.toggle()
            self?.rebuild()
          }
        }
        if let identifierError { form.label(identifierError) }

        form.label(String(localized: "Workflow scheme"), heading: true)
        form.choice(String(localized: "Workflow scheme"), [String(localized: "None"), String(localized: "Workflow")], index: plan.hasWorkflow ? 1 : 0) { [weak self] idx in
          guard let self else { return }
          let enabled = idx == 1
          self.plan.workflowEnabled = enabled
          self.plan.workflowScheme = enabled ? (self.plan.workflowScheme ?? "development") : nil
          if enabled && self.plan.stages.isEmpty { self.plan.stages = Stage.standard }
          self.persist()
          self.rebuild()
        }

        form.label(String(localized: "Execution order"), heading: true)
        form.choice(String(localized: "Execution order"), [String(localized: "Parallel"), String(localized: "Sequential")], index: sequential ? 1 : 0) { [weak self] idx in
          self?.sequential = idx == 1
          self?.persist()
        }

        form.label(String(localized: "Recurrence"), heading: true)
        form.button(list.recurrence != nil ? String(localized: "Edit recurrence…") : String(localized: "Set up recurrence…")) { [weak self] in
          guard let self, self.saveIdentifiers() else { return }
          let target = self.w.catalog.activeGroup(self.list.id) ?? self.list
          self.close()
          self.w.repeatProject = target
        }

        form.label(String(localized: "Rules"), heading: true)
        if let parent = parentList {
          form.button(
            String(localized: "Inherit from \(parent.name)"),
            inheritRules ? "checkmark.circle.fill" : "circle"
          ) { [weak self] in
            guard let self else { return }
            self.inheritRules.toggle()
            self.persist()
            self.rebuild()
          }
        }
        if let parent = parentList, inheritRules {
          let source = inheritedSource(for: .rules) ?? parent
          let ip = source.planning ?? ProjectPlan()
          let scaleLabel =
            ip.scale == "Fibonacci"
            ? String(localized: "Fibonacci (1–13)")
            : String(localized: "Linear (1–5)")
          let leadLabel =
            (ip.deadlineLead ?? 0) == 0
            ? String(localized: "Off")
            : String(localized: "\(ip.deadlineLead ?? 0)d")
          form.label(
            [
              String(localized: "Using rules from \(source.name):"),
              String(
                localized:
                  "• Focus timer on In progress: \(ip.startFocus ? String(localized: "On") : String(localized: "Off"))"
              ),
              String(
                localized:
                  "• Move to Todo when unblocked: \(ip.readyOnUnblock ? String(localized: "On") : String(localized: "Off"))"
              ),
              String(localized: "• Estimate scale: \(scaleLabel) · Deadline lead: \(leadLabel)"),
            ].joined(separator: "\n")
          )
          let inheritedRules = ip.automations ?? []
          if !inheritedRules.isEmpty {
            form.append(
              ProjectRulesEditor(
                stages: ip.stages,
                rules: inheritedRules,
                isEditable: false
              ) { _ in }
            )
          }
        } else {
          form.button(
            String(localized: "Start focus timer when entering In progress"),
            plan.startFocus ? "checkmark.circle.fill" : "circle"
          ) { [weak self] in
            self?.plan.startFocus.toggle()
            self?.persist()
            self?.rebuild()
          }
          form.button(
            String(localized: "Move task to Todo when blockers finish"),
            plan.readyOnUnblock ? "checkmark.circle.fill" : "circle"
          ) { [weak self] in
            self?.plan.readyOnUnblock.toggle()
            self?.persist()
            self?.rebuild()
          }
          form.label(String(localized: "Estimate scale"))
          form.choice(
            String(localized: "Estimate scale"),
            [String(localized: "Linear (1–5)"), String(localized: "Fibonacci (1–13)")],
            index: plan.scale == "Fibonacci" ? 1 : 0
          ) { [weak self] idx in
            self?.plan.scale = idx == 1 ? "Fibonacci" : nil
            self?.persist()
          }
          form.label(String(localized: "Deadline lead in Today"))
          form.choice(
            String(localized: "Deadline lead in Today"),
            (0...7).map {
              $0 == 0 ? String(localized: "Off") : String(localized: "\($0)d")
            },
            index: min(7, max(0, plan.deadlineLead ?? 0))
          ) { [weak self] idx in
            self?.plan.deadlineLead = idx == 0 ? nil : idx
            self?.persist()
          }
          form.append(
            ProjectRulesEditor(
              stages: plan.stages,
              rules: plan.automations ?? [],
              isEditable: true
            ) { [weak self] rules in
              self?.plan.automations = rules.isEmpty ? nil : rules
              self?.persist()
            }
          )
        }
      }
    }

  #endif
#endif
