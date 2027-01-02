import Combine
import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

enum TagColor: String, CaseIterable, Identifiable {
  case red, coral, terracotta, orange, peach, gold
  case yellow, olive, lime, sage, green, forest
  case mint, teal, cyan, sky, blue, indigo
  case lavender, purple, mauve, pink, brown, gray

  static let quick: [Self] = [.gray, .red, .orange, .yellow, .green, .teal, .blue, .purple, .pink]

  var id: String { rawValue }
  var paletteColor: HaruPaletteColor {
    HaruPaletteColor(rawValue: rawValue) ?? .gray
  }
  var label: String { paletteColor.localizedName }
  var nativeColor: HaruColors.Native { paletteColor.color }
  var subtleBackground: HaruColors.Native { paletteColor.subtleBackground }

  static func resolved(_ name: String?) -> HaruColors.Native? {
    guard let name, !name.isEmpty else { return nil }
    return HaruPaletteColor(rawValue: name.lowercased())?.color
  }
}

enum LabelAppearance {
  static func opacity(dark: Bool, active: Bool = false) -> CGFloat {
    (dark ? 0.22 : 0.16) + (active ? 0.08 : 0)
  }

  /// Darken bright palette colors on light paper and lift them on dark paper.
  static func ink(_ color: HaruColors.Native, dark: Bool, contrast: Bool) -> HaruColors.Native {
    if contrast { return HaruColors.textPrimary }
    var r: CGFloat = 0
    var g: CGFloat = 0
    var b: CGFloat = 0
    var a: CGFloat = 1
    #if os(macOS)
      let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      appearance?.performAsCurrentDrawingAppearance {
        if let rgb = color.usingColorSpace(.sRGB) {
          rgb.getRed(&r, green: &g, blue: &b, alpha: &a)
        }
      }
    #else
      let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
      color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
    #endif
    let lightness = 0.2126 * r + 0.7152 * g + 0.0722 * b
    let scale = dark
      ? min(1.0, 0.28 / max(0.001, 1.0 - lightness))
      : min(1.0, 0.37 / max(0.001, lightness))
    func channel(_ value: CGFloat) -> CGFloat {
      dark ? 1.0 - (1.0 - value) * scale : value * scale
    }
    #if os(macOS)
      return NSColor(srgbRed: channel(r), green: channel(g), blue: channel(b), alpha: 1)
    #else
      return UIColor(red: channel(r), green: channel(g), blue: channel(b), alpha: 1)
    #endif
  }
}

#if os(macOS)

  private final class OrgFlippedView: NSView {
    override var isFlipped: Bool { true }
  }

  private final class OrgSwatchButton: NSButton {
    let swatchColor: NSColor
    let isDefaultReset: Bool
    var isChosen = false { didSet { needsDisplay = true } }
    var onTap: (() -> Void)?

    init(color: NSColor, title: String, isDefaultReset: Bool = false, onTap: @escaping () -> Void) {
      self.swatchColor = color
      self.isDefaultReset = isDefaultReset
      self.onTap = onTap
      super.init(frame: .zero)
      self.title = ""
      isBordered = false
      setAccessibilityLabel(title)
      toolTip = title
      target = self
      action = #selector(pressed)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic swatch") }

    @objc private func pressed() { onTap?() }

    override func draw(_ dirtyRect: NSRect) {
      let circleRect = CGRect(x: (bounds.width - 18) / 2, y: (bounds.height - 18) / 2, width: 18, height: 18)
      swatchColor.setFill()
      NSBezierPath(ovalIn: circleRect).fill()
      if isChosen {
        let ringRect = circleRect.insetBy(dx: -3, dy: -3)
        HaruColors.primaryTone(opacity: 0.85).setStroke()
        let ring = NSBezierPath(ovalIn: ringRect)
        ring.lineWidth = 2
        ring.stroke()
      }
    }
  }

  private final class OrgActionButton: NSButton {
    var onClick: () -> Void
    init(_ title: String, onClick: @escaping () -> Void) {
      self.onClick = onClick
      super.init(frame: .zero)
      self.title = title
      isBordered = false
      font = HaruTypography.compactControl
      target = self
      action = #selector(pressed)
    }
    required init?(coder: NSCoder) { fatalError("Programmatic OrgActionButton") }
    @objc private func pressed() { onClick() }
  }

  private final class OrgCardContainer: NSView {
    var highlighted = false { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
      let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
      let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
      HaruColors.surfaceCard.setFill()
      path.fill()
      (highlighted ? HaruColors.accent.withAlphaComponent(0.45) : HaruColors.primaryTone(opacity: 0.08)).setStroke()
      path.lineWidth = 1
      path.stroke()
    }
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      needsDisplay = true
    }
  }

  final class CollectionEditor: NSViewController, NSTextFieldDelegate {
    private let domain: Kind
    private let kind: GroupKind
    private var catalog: Catalog
    private var error: String?
    private let save: (CollectionRecord) -> Bool

    private var newName = ""
    private var newParentID: String?
    private var newColor: String?
    private var editingID: String?
    private var editingDraft = CollectionRecord(kind: .project, name: "")
    private var localRecords: [CollectionRecord] = []

    private let headerBar = NSView()
    private let createBar = NSView()
    private let scrollView = NSScrollView()
    private let listStack = NSStackView()
    private let nameField = NSTextField()
    private let addButton = NSButton()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private var newParentPopup: NSPopUpButton?
    private var newParentIDs: [String?] = []
    private var newColorButtons: [OrgSwatchButton] = []

    init(
      domain: Kind,
      kind: GroupKind,
      catalog: Catalog,
      error: String?,
      save: @escaping (CollectionRecord) -> Bool
    ) {
      self.domain = domain
      self.kind = kind
      self.catalog = catalog
      self.error = error
      self.save = save
      self.localRecords = catalog.groups(kind, includeArchived: true)
      super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic CollectionEditor") }

    override func loadView() {
      let root = DesktopSurface(HaruColors.surfaceBase)
      preferredContentSize = CGSize(width: 440, height: 480)
      root.frame = NSRect(origin: .zero, size: preferredContentSize)
      view = root

      buildLayout(in: root)
      reloadList()
    }

    override func viewDidAppear() {
      super.viewDidAppear()
      view.window?.makeFirstResponder(nameField)
    }

    private func closeSheet() {
      if let sheet = view.window, let parent = sheet.sheetParent {
        parent.endSheet(sheet)
      } else {
        dismiss(nil)
      }
    }

    override func cancelOperation(_ sender: Any?) { closeSheet() }

    private func buildLayout(in root: NSView) {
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

      // Header
      let headerStack = NSStackView()
      headerStack.orientation = .horizontal
      headerStack.alignment = .centerY
      headerStack.edgeInsets = NSEdgeInsets(top: 14, left: 18, bottom: 14, right: 18)
      let titleLabel = NSTextField(labelWithString: domain.groupPluralLabel(kind))
      titleLabel.font = .systemFont(ofSize: 16, weight: .bold)
      titleLabel.textColor = HaruColors.textPrimary
      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      let doneButton = NSButton(title: String(localized: "Done"), target: self, action: #selector(doneTapped))
      doneButton.bezelStyle = .rounded
      doneButton.keyEquivalent = "\u{1b}"
      headerStack.addArrangedSubview(titleLabel)
      headerStack.addArrangedSubview(spacer)
      headerStack.addArrangedSubview(doneButton)
      outer.addArrangedSubview(headerStack)
      headerStack.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true

      outer.addArrangedSubview(makeDivider(in: outer))

      // Quick-create bar
      let createContainer = DesktopSurface(HaruColors.surfaceSecondary)
      let createStack = NSStackView()
      createStack.orientation = .vertical
      createStack.alignment = .leading
      createStack.spacing = 8
      createStack.translatesAutoresizingMaskIntoConstraints = false
      createContainer.addSubview(createStack)
      NSLayoutConstraint.activate([
        createStack.leadingAnchor.constraint(equalTo: createContainer.leadingAnchor, constant: 18),
        createStack.trailingAnchor.constraint(equalTo: createContainer.trailingAnchor, constant: -18),
        createStack.topAnchor.constraint(equalTo: createContainer.topAnchor, constant: 12),
        createStack.bottomAnchor.constraint(equalTo: createContainer.bottomAnchor, constant: -12),
      ])

      let inputRow = NSStackView()
      inputRow.orientation = .horizontal
      inputRow.spacing = 8
      nameField.placeholderString = String(localized: "New \(domain.groupLabel(kind).lowercased()) name…")
      nameField.bezelStyle = .roundedBezel
      nameField.font = HaruTypography.input
      nameField.delegate = self
      nameField.target = self
      nameField.action = #selector(createQuick)
      addButton.title = String(localized: "Add")
      addButton.bezelStyle = .rounded
      addButton.bezelColor = HaruColors.primaryAction
      addButton.contentTintColor = HaruColors.onPrimaryAction
      addButton.target = self
      addButton.action = #selector(createQuick)
      addButton.isEnabled = false
      inputRow.addArrangedSubview(nameField)
      inputRow.addArrangedSubview(addButton)
      createStack.addArrangedSubview(inputRow)
      inputRow.widthAnchor.constraint(equalTo: createStack.widthAnchor).isActive = true

      if kind == .tag {
        let colorGrid = makeColorGrid(
          selectedColor: newColor,
          onSelect: { [weak self] chosen in
            self?.newColor = chosen
            self?.refreshNewColorSwatches()
          }
        )
        createStack.addArrangedSubview(colorGrid.container)
        colorGrid.container.widthAnchor.constraint(equalTo: createStack.widthAnchor).isActive = true
        newColorButtons = colorGrid.buttons
      }

      if let parent = kind.parentKind, !catalog.groups(parent).isEmpty {
        let parentRow = NSStackView()
        parentRow.orientation = .horizontal
        parentRow.spacing = 8
        let lbl = NSTextField(labelWithString: String(localized: "In \(domain.groupLabel(parent).lowercased())"))
        lbl.font = HaruTypography.supporting
        lbl.textColor = HaruColors.textSecondary
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.controlSize = .small
        popup.font = HaruTypography.compactControl
        newParentIDs = [nil]
        popup.addItem(withTitle: String(localized: "None"))
        for group in catalog.groups(parent) {
          newParentIDs.append(group.id)
          popup.addItem(withTitle: catalog.label(group.id))
        }
        popup.target = self
        popup.action = #selector(newParentChanged(_:))
        newParentPopup = popup
        parentRow.addArrangedSubview(lbl)
        parentRow.addArrangedSubview(popup)
        createStack.addArrangedSubview(parentRow)
      }

      errorLabel.font = HaruTypography.supporting
      errorLabel.textColor = HaruColors.validationError
      errorLabel.isHidden = (error ?? "").isEmpty
      errorLabel.stringValue = error ?? ""
      createStack.addArrangedSubview(errorLabel)

      outer.addArrangedSubview(createContainer)
      createContainer.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true

      outer.addArrangedSubview(makeDivider(in: outer))

      // Scrollable list
      scrollView.drawsBackground = false
      scrollView.hasVerticalScroller = true
      scrollView.autohidesScrollers = true
      let doc = OrgFlippedView()
      doc.translatesAutoresizingMaskIntoConstraints = false
      listStack.orientation = .vertical
      listStack.alignment = .leading
      listStack.spacing = 6
      listStack.translatesAutoresizingMaskIntoConstraints = false
      doc.addSubview(listStack)
      NSLayoutConstraint.activate([
        listStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 14),
        listStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -14),
        listStack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 14),
        listStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -14),
      ])
      scrollView.documentView = doc
      outer.addArrangedSubview(scrollView)
      scrollView.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true
      scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
      doc.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor).isActive = true
    }

    private func makeDivider(in parent: NSView) -> NSBox {
      let box = NSBox()
      box.boxType = .separator
      parent.addSubview(box)
      box.widthAnchor.constraint(equalTo: parent.widthAnchor).isActive = true
      return box
    }

    private func makeColorGrid(
      selectedColor: String?,
      onSelect: @escaping (String?) -> Void
    ) -> (container: NSView, buttons: [OrgSwatchButton]) {
      let wrapper = NSStackView()
      wrapper.orientation = .vertical
      wrapper.alignment = .leading
      wrapper.spacing = 6

      let topRow = NSStackView()
      topRow.orientation = .horizontal
      let lbl = NSTextField(labelWithString: String(localized: "Color"))
      lbl.font = HaruTypography.supporting
      lbl.textColor = HaruColors.textSecondary
      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      let reset = OrgActionButton(String(localized: "Default color")) { onSelect(nil) }
      reset.font = HaruTypography.supporting
      reset.contentTintColor = selectedColor == nil ? HaruColors.textPrimary : HaruColors.textSecondary
      topRow.addArrangedSubview(lbl)
      topRow.addArrangedSubview(spacer)
      topRow.addArrangedSubview(reset)
      wrapper.addArrangedSubview(topRow)
      topRow.widthAnchor.constraint(equalTo: wrapper.widthAnchor).isActive = true

      var buttons = [OrgSwatchButton]()
      let all = TagColor.allCases
      let columns = 8
      for rowStart in stride(from: 0, to: all.count, by: columns) {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 6
        for option in all[rowStart..<min(rowStart + columns, all.count)] {
          let btn = OrgSwatchButton(color: option.nativeColor, title: option.label) {
            onSelect(option.rawValue)
          }
          btn.isChosen = selectedColor?.lowercased() == option.rawValue
          btn.widthAnchor.constraint(equalToConstant: 24).isActive = true
          btn.heightAnchor.constraint(equalToConstant: 24).isActive = true
          row.addArrangedSubview(btn)
          buttons.append(btn)
        }
        wrapper.addArrangedSubview(row)
      }
      return (wrapper, buttons)
    }

    private func refreshNewColorSwatches() {
      for (idx, option) in TagColor.allCases.enumerated() where idx < newColorButtons.count {
        newColorButtons[idx].isChosen = newColor?.lowercased() == option.rawValue
      }
    }

    @objc private func doneTapped() { closeSheet() }

    @objc private func newParentChanged(_ sender: NSPopUpButton) {
      let idx = sender.indexOfSelectedItem
      newParentID = newParentIDs.indices.contains(idx) ? newParentIDs[idx] : nil
    }

    func controlTextDidChange(_ obj: Notification) {
      if (obj.object as? NSTextField) === nameField {
        newName = nameField.stringValue
        addButton.isEnabled = !newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }
    }

    @objc private func createQuick() {
      let trimmed = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return }
      var record = CollectionRecord(kind: kind, name: trimmed)
      record.parentID = newParentID
      if kind == .tag { record.color = newColor }
      if save(record) {
        localRecords.append(record)
        newColor = nil
        newName = ""
        nameField.stringValue = ""
        addButton.isEnabled = false
        refreshNewColorSwatches()
        reloadList()
        view.window?.makeFirstResponder(nameField)
      }
    }

    private func reloadList() {
      listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
      if localRecords.isEmpty {
        let empty = NSTextField(wrappingLabelWithString: String(
          localized: "No \(domain.groupPluralLabel(kind).lowercased()) yet.\nType a name above and press Return to create one."
        ))
        empty.font = HaruTypography.body
        empty.textColor = HaruColors.textSecondary
        empty.alignment = .center
        listStack.addArrangedSubview(empty)
        empty.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        return
      }

      for group in localRecords {
        let isEditing = editingID == group.id
        let card = OrgCardContainer()
        card.highlighted = isEditing
        let cardStack = NSStackView()
        cardStack.orientation = .vertical
        cardStack.alignment = .leading
        cardStack.spacing = 8
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(cardStack)
        NSLayoutConstraint.activate([
          cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
          cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
          cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
          cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
        ])

        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 10

        let iconView = NSImageView()
        iconView.image = NSImage(systemSymbolName: kind == .tag ? "number" : "folder", accessibilityDescription: nil)
        iconView.contentTintColor = TagColor.resolved(group.color) ?? HaruColors.textSecondary
        iconView.widthAnchor.constraint(equalToConstant: 18).isActive = true

        let titleCol = NSStackView()
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 2
        let displayTitle = catalog.activeGroup(group.id) != nil ? catalog.label(group.id) : group.name
        let nameLbl = NSTextField(labelWithString: displayTitle)
        nameLbl.font = .systemFont(ofSize: 13.5, weight: isEditing ? .semibold : .regular)
        nameLbl.textColor = HaruColors.textPrimary
        nameLbl.lineBreakMode = .byTruncatingTail
        titleCol.addArrangedSubview(nameLbl)
        if group.retired == true {
          let inactive = NSTextField(labelWithString: String(localized: "Inactive"))
          inactive.font = HaruTypography.supporting
          inactive.textColor = HaruColors.textSecondary
          titleCol.addArrangedSubview(inactive)
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let editBtn = OrgActionButton(isEditing ? String(localized: "Close") : String(localized: "Edit")) { [weak self] in
          guard let self else { return }
          if self.editingID == group.id {
            self.editingID = nil
          } else {
            self.editingDraft = group
            self.editingID = group.id
          }
          self.reloadList()
        }
        editBtn.font = HaruTypography.compactControlMedium
        editBtn.contentTintColor = HaruColors.accent

        headerRow.addArrangedSubview(iconView)
        headerRow.addArrangedSubview(titleCol)
        headerRow.addArrangedSubview(spacer)
        headerRow.addArrangedSubview(editBtn)
        cardStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true

        if isEditing {
          let sep = NSBox()
          sep.boxType = .separator
          cardStack.addArrangedSubview(sep)
          sep.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true

          let editForm = buildEditForm(for: group)
          cardStack.addArrangedSubview(editForm)
          editForm.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true
        }

        listStack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
      }
    }

    private func buildEditForm(for original: CollectionRecord) -> NSView {
      let stack = NSStackView()
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 10

      let editName = NSTextField(string: editingDraft.name)
      editName.placeholderString = String(localized: "Name")
      editName.bezelStyle = .roundedBezel
      editName.font = HaruTypography.input
      stack.addArrangedSubview(editName)
      editName.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      var parentPopup: NSPopUpButton?
      var parentOptionIDs: [String?] = [nil]
      if let parent = editingDraft.kind.parentKind {
        let excluded = catalog.descendants(of: editingDraft.id, kind: parent).union([editingDraft.id])
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        let lbl = NSTextField(labelWithString: String(localized: "Parent \(domain.groupLabel(parent).lowercased())"))
        lbl.font = HaruTypography.propertyLabel
        lbl.textColor = HaruColors.textSecondary
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.controlSize = .small
        popup.addItem(withTitle: String(localized: "None"))
        var selectedIdx = 0
        for g in catalog.groups(parent) where !excluded.contains(g.id) {
          parentOptionIDs.append(g.id)
          popup.addItem(withTitle: catalog.label(g.id))
          if g.id == editingDraft.parentID { selectedIdx = parentOptionIDs.count - 1 }
        }
        popup.selectItem(at: selectedIdx)
        parentPopup = popup
        row.addArrangedSubview(lbl)
        row.addArrangedSubview(popup)
        stack.addArrangedSubview(row)
      }

      if editingDraft.kind == .tag {
        let grid = makeColorGrid(selectedColor: editingDraft.color) { [weak self] chosen in
          self?.editingDraft.color = chosen
          self?.reloadList()
        }
        stack.addArrangedSubview(grid.container)
        grid.container.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      }

      var exclusiveCheck: NSButton?
      var mergePopup: NSPopUpButton?
      var mergeIDs: [String?] = [nil]
      #if TASKS
        if editingDraft.kind == .tag {
          let check = NSButton(checkboxWithTitle: String(localized: "Allow only one child label per task"), target: nil, action: nil)
          check.state = editingDraft.exclusiveChildren == true ? .on : .off
          check.font = HaruTypography.compactControl
          exclusiveCheck = check
          stack.addArrangedSubview(check)

          if editingDraft.revision > 0 {
            if editingDraft.retired == true {
              let restoreBtn = OrgActionButton(String(localized: "Restore label")) { [weak self] in
                self?.editingDraft.retired = nil
                self?.reloadList()
              }
              restoreBtn.contentTintColor = HaruColors.accent
              stack.addArrangedSubview(restoreBtn)
            }
            if !catalog.records.contains(where: { $0.parentID == editingDraft.id }) {
              let row = NSStackView()
              row.orientation = .horizontal
              row.spacing = 8
              let lbl = NSTextField(labelWithString: String(localized: "Merge into"))
              lbl.font = HaruTypography.propertyLabel
              lbl.textColor = HaruColors.textSecondary
              let popup = NSPopUpButton(frame: .zero, pullsDown: false)
              popup.controlSize = .small
              popup.addItem(withTitle: String(localized: "Keep separate"))
              var selIdx = 0
              for g in catalog.groups(.tag) where g.id != editingDraft.id {
                mergeIDs.append(g.id)
                popup.addItem(withTitle: catalog.label(g.id))
                if g.id == editingDraft.mergedInto { selIdx = mergeIDs.count - 1 }
              }
              popup.selectItem(at: selIdx)
              mergePopup = popup
              row.addArrangedSubview(lbl)
              row.addArrangedSubview(popup)
              stack.addArrangedSubview(row)
            }
          }
        }
      #endif

      var bodyTextView: NSTextView?
      if editingDraft.kind == .template {
        let bodyScroll = NSScrollView()
        bodyScroll.hasVerticalScroller = true
        bodyScroll.borderType = .bezelBorder
        let tv = NSTextView()
        tv.isEditable = true
        tv.font = HaruTypography.body
        tv.string = editingDraft.body
        bodyScroll.documentView = tv
        bodyScroll.heightAnchor.constraint(equalToConstant: 110).isActive = true
        stack.addArrangedSubview(bodyScroll)
        bodyScroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        bodyTextView = tv
      }

      let btnRow = NSStackView()
      btnRow.orientation = .horizontal
      let cancelBtn = OrgActionButton(String(localized: "Cancel")) { [weak self] in
        self?.editingID = nil
        self?.reloadList()
      }
      cancelBtn.bezelStyle = .rounded
      cancelBtn.isBordered = true
      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      let saveBtn = OrgActionButton(String(localized: "Save changes")) { [weak self] in
        guard let self else { return }
        var next = self.editingDraft
        next.name = editName.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !next.name.isEmpty else { return }
        if let popup = parentPopup {
          let idx = popup.indexOfSelectedItem
          next.parentID = parentOptionIDs.indices.contains(idx) ? parentOptionIDs[idx] : nil
        }
        if let check = exclusiveCheck {
          next.exclusiveChildren = check.state == .on
        }
        if let popup = mergePopup {
          let idx = popup.indexOfSelectedItem
          next.mergedInto = mergeIDs.indices.contains(idx) ? mergeIDs[idx] : nil
        }
        if let tv = bodyTextView {
          next.body = tv.string
        }
        if self.save(next) {
          if let i = self.localRecords.firstIndex(where: { $0.id == next.id }) {
            if next.mergedInto != nil {
              self.localRecords.remove(at: i)
            } else {
              self.localRecords[i] = next
            }
          }
          self.editingID = nil
          self.reloadList()
        }
      }
      saveBtn.bezelStyle = .rounded
      saveBtn.isBordered = true
      saveBtn.bezelColor = HaruColors.primaryAction
      saveBtn.contentTintColor = HaruColors.onPrimaryAction
      btnRow.addArrangedSubview(cancelBtn)
      btnRow.addArrangedSubview(spacer)
      btnRow.addArrangedSubview(saveBtn)
      stack.addArrangedSubview(btnRow)
      btnRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      return stack
    }
  }

  #if TASKS
    final class TaskLabelManagement: NSViewController {
      private let library: TaskList
      private var editor: CollectionEditor?
      private var subscription: AnyCancellable?

      init(library: TaskList) {
        self.library = library
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic TaskLabelManagement") }

      override func loadView() {
        let root = DesktopSurface(HaruColors.surfaceBase)
        preferredContentSize = CGSize(width: 500, height: 500)
        root.frame = NSRect(origin: .zero, size: preferredContentSize)
        view = root

        let child = CollectionEditor(
          domain: .tasks,
          kind: .tag,
          catalog: library.catalog,
          error: library.error,
          save: { [weak library] record in library?.saveGroup(record) ?? false }
        )
        addChild(child)
        child.view.frame = root.bounds
        child.view.autoresizingMask = [.width, .height]
        root.addSubview(child.view)
        editor = child
      }
    }
  #endif

#else

  final class CollectionEditor: UIViewController {
    private let domain: Kind
    private let kind: GroupKind
    private var catalog: Catalog
    private var error: String?
    private let save: (CollectionRecord) -> Bool

    private var localRecords: [CollectionRecord] = []
    private var newParentID: String?
    private var newColor: String?
    private var editingID: String?
    private var editingDraft = CollectionRecord(kind: .project, name: "")

    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let nameField = UITextField()
    private let addButton = UIButton(type: .system)
    private let listStack = UIStackView()

    init(
      domain: Kind,
      kind: GroupKind,
      catalog: Catalog,
      error: String?,
      save: @escaping (CollectionRecord) -> Bool
    ) {
      self.domain = domain
      self.kind = kind
      self.catalog = catalog
      self.error = error
      self.save = save
      self.localRecords = catalog.groups(kind, includeArchived: true)
      super.init(nibName: nil, bundle: nil)
      title = domain.groupPluralLabel(kind)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic CollectionEditor") }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = HaruColors.surfaceBase
      navigationItem.rightBarButtonItem = UIBarButtonItem(
        barButtonSystemItem: .done,
        target: self,
        action: #selector(doneTapped)
      )

      scrollView.keyboardDismissMode = .interactive
      scrollView.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(scrollView)
      NSLayoutConstraint.activate([
        scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      ])

      stack.axis = .vertical
      stack.spacing = 14
      stack.translatesAutoresizingMaskIntoConstraints = false
      scrollView.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
        stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
        stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 16),
        stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
        stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),
      ])

      buildCreateBar()

      listStack.axis = .vertical
      listStack.spacing = 8
      stack.addArrangedSubview(listStack)
      reloadList()
    }

    @objc private func doneTapped() { dismiss(animated: true) }

    private func buildCreateBar() {
      let row = UIStackView()
      row.axis = .horizontal
      row.spacing = 8
      nameField.placeholder = String(localized: "New \(domain.groupLabel(kind).lowercased()) name…")
      nameField.borderStyle = .roundedRect
      nameField.font = HaruTypography.input
      nameField.adjustsFontForContentSizeCategory = true
      nameField.returnKeyType = .done
      nameField.addAction(UIAction { [weak self] _ in self?.updateAddState() }, for: .editingChanged)
      nameField.addAction(UIAction { [weak self] _ in self?.createQuick() }, for: .editingDidEndOnExit)

      var config = UIButton.Configuration.filled()
      config.title = String(localized: "Add")
      config.baseBackgroundColor = HaruColors.primaryAction
      config.baseForegroundColor = HaruColors.onPrimaryAction
      addButton.configuration = config
      addButton.isEnabled = false
      addButton.addAction(UIAction { [weak self] _ in self?.createQuick() }, for: .touchUpInside)
      addButton.setContentHuggingPriority(.required, for: .horizontal)

      row.addArrangedSubview(nameField)
      row.addArrangedSubview(addButton)
      stack.addArrangedSubview(row)

      if kind == .tag {
        stack.addArrangedSubview(makeColorRow(selected: newColor) { [weak self] chosen in
          self?.newColor = chosen
        })
      }

      if let parent = kind.parentKind, !catalog.groups(parent).isEmpty {
        let btn = UIButton(type: .system)
        btn.showsMenuAsPrimaryAction = true
        btn.changesSelectionAsPrimaryAction = true
        btn.contentHorizontalAlignment = .leading
        var actions: [UIAction] = [
          UIAction(title: String(localized: "In \(domain.groupLabel(parent).lowercased()): None"), state: .on) { [weak self] _ in
            self?.newParentID = nil
          }
        ]
        for group in catalog.groups(parent) {
          actions.append(UIAction(title: catalog.label(group.id)) { [weak self] _ in
            self?.newParentID = group.id
          })
        }
        btn.menu = UIMenu(children: actions)
        stack.addArrangedSubview(btn)
      }

      if let error, !error.isEmpty {
        let lbl = UILabel()
        lbl.text = error
        lbl.font = HaruTypography.supporting
        lbl.textColor = HaruColors.validationError
        lbl.numberOfLines = 0
        stack.addArrangedSubview(lbl)
      }
    }

    private func makeColorRow(selected: String?, onSelect: @escaping (String?) -> Void) -> UIView {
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
        row.heightAnchor.constraint(equalToConstant: 32),
        scroll.heightAnchor.constraint(equalToConstant: 32),
      ])

      let clearBtn = UIButton(type: .system, primaryAction: UIAction(title: String(localized: "Default")) { _ in onSelect(nil) })
      clearBtn.titleLabel?.font = HaruTypography.supporting
      row.addArrangedSubview(clearBtn)

      for option in TagColor.allCases {
        let btn = UIButton(type: .custom)
        btn.backgroundColor = option.nativeColor
        btn.layer.cornerRadius = 12
        btn.accessibilityLabel = option.label
        if selected?.lowercased() == option.rawValue {
          btn.layer.borderWidth = 2
          btn.layer.borderColor = HaruColors.textPrimary.cgColor
        }
        btn.widthAnchor.constraint(equalToConstant: 24).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 24).isActive = true
        btn.addAction(UIAction { _ in onSelect(option.rawValue) }, for: .touchUpInside)
        row.addArrangedSubview(btn)
      }
      return scroll
    }

    private func updateAddState() {
      addButton.isEnabled = !(nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func createQuick() {
      let trimmed = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return }
      var record = CollectionRecord(kind: kind, name: trimmed)
      record.parentID = newParentID
      if kind == .tag { record.color = newColor }
      if save(record) {
        localRecords.append(record)
        newColor = nil
        nameField.text = ""
        updateAddState()
        reloadList()
      }
    }

    private func reloadList() {
      listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
      if localRecords.isEmpty {
        let empty = UILabel()
        empty.text = String(localized: "No \(domain.groupPluralLabel(kind).lowercased()) yet")
        empty.font = HaruTypography.body
        empty.textColor = HaruColors.textSecondary
        empty.textAlignment = .center
        listStack.addArrangedSubview(empty)
        return
      }

      for group in localRecords {
        let isEditing = editingID == group.id
        let card = UIView()
        card.backgroundColor = HaruColors.surfaceCard
        card.layer.cornerRadius = 10
        card.layer.borderWidth = 1
        card.layer.borderColor = (isEditing ? HaruColors.accent : HaruColors.borderSubtle).cgColor

        let cardStack = UIStackView()
        cardStack.axis = .vertical
        cardStack.spacing = 10
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(cardStack)
        NSLayoutConstraint.activate([
          cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
          cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
          cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
          cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])

        let header = UIStackView()
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 10

        let icon = UIImageView(image: UIImage(systemName: kind == .tag ? "number" : "folder"))
        icon.tintColor = TagColor.resolved(group.color) ?? HaruColors.textSecondary
        icon.setContentHuggingPriority(.required, for: .horizontal)

        let label = UILabel()
        label.text = catalog.activeGroup(group.id) != nil ? catalog.label(group.id) : group.name
        label.font = HaruTypography.body
        label.textColor = HaruColors.textPrimary

        let editBtn = UIButton(
          type: .system,
          primaryAction: UIAction(title: isEditing ? String(localized: "Close") : String(localized: "Edit")) { [weak self] _ in
            guard let self else { return }
            if self.editingID == group.id {
              self.editingID = nil
            } else {
              self.editingDraft = group
              self.editingID = group.id
            }
            self.reloadList()
          }
        )
        editBtn.setContentHuggingPriority(.required, for: .horizontal)

        header.addArrangedSubview(icon)
        header.addArrangedSubview(label)
        header.addArrangedSubview(editBtn)
        cardStack.addArrangedSubview(header)

        if isEditing {
          let editField = UITextField()
          editField.text = editingDraft.name
          editField.placeholder = String(localized: "Name")
          editField.borderStyle = .roundedRect
          editField.font = HaruTypography.input
          cardStack.addArrangedSubview(editField)

          if editingDraft.kind == .tag {
            cardStack.addArrangedSubview(makeColorRow(selected: editingDraft.color) { [weak self] chosen in
              self?.editingDraft.color = chosen
              self?.reloadList()
            })
          }

          let actions = UIStackView()
          actions.axis = .horizontal
          actions.spacing = 8
          let cancelBtn = UIButton(type: .system, primaryAction: UIAction(title: String(localized: "Cancel")) { [weak self] _ in
            self?.editingID = nil
            self?.reloadList()
          })
          var saveConfig = UIButton.Configuration.filled()
          saveConfig.title = String(localized: "Save changes")
          saveConfig.baseBackgroundColor = HaruColors.primaryAction
          saveConfig.baseForegroundColor = HaruColors.onPrimaryAction
          let saveBtn = UIButton(configuration: saveConfig, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            var next = self.editingDraft
            next.name = (editField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !next.name.isEmpty else { return }
            if self.save(next) {
              if let i = self.localRecords.firstIndex(where: { $0.id == next.id }) {
                self.localRecords[i] = next
              }
              self.editingID = nil
              self.reloadList()
            }
          })
          actions.addArrangedSubview(cancelBtn)
          actions.addArrangedSubview(UIView())
          actions.addArrangedSubview(saveBtn)
          cardStack.addArrangedSubview(actions)
        }

        listStack.addArrangedSubview(card)
      }
    }
  }

  #if TASKS
    final class TaskLabelManagement: UIViewController {
      private let library: TaskList
      private var editor: CollectionEditor?

      init(library: TaskList) {
        self.library = library
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "Labels")
      }

      required init?(coder: NSCoder) { fatalError("Programmatic TaskLabelManagement") }

      override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(
          barButtonSystemItem: .done,
          target: self,
          action: #selector(doneTapped)
        )
        let child = CollectionEditor(
          domain: .tasks,
          kind: .tag,
          catalog: library.catalog,
          error: library.error,
          save: { [weak library] record in library?.saveGroup(record) ?? false }
        )
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(child.view)
        child.didMove(toParent: self)
        editor = child
      }

      @objc private func doneTapped() { dismiss(animated: true) }
    }
  #endif

#endif
