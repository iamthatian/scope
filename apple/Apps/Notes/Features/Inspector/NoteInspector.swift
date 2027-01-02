#if NOTES
  import Combine
  import Foundation
  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  private final class MetadataDraft {
    var aliases: String
    var properties: [NoteProperty]
    var related = NoteRelations()

    init(_ row: Note) {
      aliases = (row.aliases ?? []).joined(separator: "\n")
      properties = row.properties ?? []
    }

    struct Payload: Encodable {
      let aliases: [String]
      let properties: [NoteProperty]
    }

    func encoded() throws -> String {
      let fields = Payload(
        aliases: aliases.split(whereSeparator: \.isNewline).map {
          $0.trimmingCharacters(in: .whitespaces)
        },
        properties: properties
      )
      return String(decoding: try JSONEncoder().encode(fields), as: UTF8.self)
    }
  }

  private enum NoteSidebarTab: Int, CaseIterable {
    case details = 0
    case outline = 1
    case graph = 2

    var title: String {
      switch self {
      case .details: return "Details"
      case .outline: return "Outline"
      case .graph: return "Graph"
      }
    }
  }

  private let propertyTypeOptions: [(id: String, title: String, symbol: String)] = [
    ("text", "Text", "text.alignleft"),
    ("number", "Number", "number"),
    ("date", "Date", "calendar"),
    ("reference", "Note", "doc.text"),
  ]

  private func formatISODate(_ date: Date) -> String {
    let comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
    guard let y = comps.year, let m = comps.month, let d = comps.day else { return "" }
    return String(format: "%04d-%02d-%02d", y, m, d)
  }

  #if os(macOS)
    final class NoteInspector: NSView, NSTextViewDelegate {
      private let w: Notebook
      private var row: Note
      private let onClose: (() -> Void)?
      private let onJumpToOffset: ((Int) -> Void)?

      private let draft: MetadataDraft
      private var tab: NoteSidebarTab = .details
      private var lastRevision: Int
      private var cancellables = Set<AnyCancellable>()

      private let headerView = NSView()
      private let segmented = NSSegmentedControl()
      private let closeButton = NSButton()
      private let headerSaveButton = NSButton()
      private let headerDivider = NSView()
      private let scrollView = NSScrollView()
      private let documentView = FlippedStackContainer()
      private let contentStack = NSStackView()
      private let errorLabel = NSTextField(wrappingLabelWithString: "")
      private var aliasesTextView: NSTextView?
      private var summarySaveButton: NSButton?
      private var outlineView: OutlineNavigatorView?
      private weak var summaryTitleLabel: NSTextField?
      private weak var summaryMetaLabel: NSTextField?
      private var appearanceUpdates: [() -> Void] = []

      private final class FlippedStackContainer: NSView {
        override var isFlipped: Bool { true }
      }

      init(
        w: Notebook,
        row: Note,
        onClose: (() -> Void)? = nil,
        onJumpToOffset: ((Int) -> Void)? = nil
      ) {
        self.w = w
        self.row = row
        self.onClose = onClose
        self.onJumpToOffset = onJumpToOffset
        self.draft = MetadataDraft(row)
        self.lastRevision = row.revision
        super.init(frame: .zero)
        setup()
        bind()
        loadRelated()
        rebuildTabContent()
      }

      required init?(coder: NSCoder) { nil }

      override var isFlipped: Bool { true }

      override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        wantsLayer = true
        layer?.backgroundColor = HaruColors.surfaceSidebar.cgColor
        headerDivider.layer?.backgroundColor = HaruColors.divider.cgColor
        for update in appearanceUpdates { update() }
      }

      private func trackBackground(_ view: NSView, _ color: @escaping () -> NSColor) {
        view.wantsLayer = true
        view.layer?.backgroundColor = color().cgColor
        appearanceUpdates.append { [weak view] in
          view?.layer?.backgroundColor = color().cgColor
        }
      }

      private func trackBorder(_ view: NSView, _ color: @escaping () -> NSColor) {
        view.wantsLayer = true
        view.layer?.borderColor = color().cgColor
        appearanceUpdates.append { [weak view] in
          view?.layer?.borderColor = color().cgColor
        }
      }

      private var hasChanges: Bool {
        draft.properties != (row.properties ?? [])
          || draft.aliases != (row.aliases ?? []).joined(separator: "\n")
      }

      private func setup() {
        wantsLayer = true
        layer?.backgroundColor = HaruColors.surfaceSidebar.cgColor

        headerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(headerView)

        segmented.segmentCount = NoteSidebarTab.allCases.count
        for item in NoteSidebarTab.allCases {
          segmented.setLabel(item.title, forSegment: item.rawValue)
        }
        segmented.selectedSegment = tab.rawValue
        segmented.segmentStyle = .rounded
        segmented.target = self
        segmented.action = #selector(tabChanged)
        segmented.translatesAutoresizingMaskIntoConstraints = false

        headerView.addSubview(segmented)

        if onClose != nil {
          closeButton.isBordered = false
          closeButton.image = NSImage(
            systemSymbolName: "xmark", accessibilityDescription: "Close")
          closeButton.setAccessibilityLabel(String(localized: "Close"))
          closeButton.target = self
          closeButton.action = #selector(closePressed)
          closeButton.translatesAutoresizingMaskIntoConstraints = false
          headerView.addSubview(closeButton)
          NSLayoutConstraint.activate([
            segmented.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 12),
            segmented.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -10),
            closeButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 24),
            closeButton.heightAnchor.constraint(equalToConstant: 24),
            segmented.trailingAnchor.constraint(
              lessThanOrEqualTo: closeButton.leadingAnchor, constant: -8),
          ])
        } else {
          headerSaveButton.title = "Save"
          headerSaveButton.bezelStyle = .rounded
          headerSaveButton.contentTintColor = Kind.notes.tint
          headerSaveButton.target = self
          headerSaveButton.action = #selector(savePressed)
          headerSaveButton.isHidden = !hasChanges
          headerSaveButton.translatesAutoresizingMaskIntoConstraints = false
          headerView.addSubview(headerSaveButton)
          NSLayoutConstraint.activate([
            segmented.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 12),
            segmented.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            headerSaveButton.trailingAnchor.constraint(
              equalTo: headerView.trailingAnchor, constant: -12),
            headerSaveButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            segmented.trailingAnchor.constraint(
              lessThanOrEqualTo: headerSaveButton.leadingAnchor, constant: -8),
          ])
        }

        headerDivider.wantsLayer = true
        headerDivider.layer?.backgroundColor = HaruColors.divider.cgColor
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        addSubview(headerDivider)

        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        documentView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 14
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.textColor = HaruColors.validationError
        errorLabel.isHidden = true

        documentView.addSubview(contentStack)
        scrollView.documentView = documentView
        addSubview(scrollView)

        NSLayoutConstraint.activate([
          headerView.topAnchor.constraint(equalTo: topAnchor),
          headerView.leadingAnchor.constraint(equalTo: leadingAnchor),
          headerView.trailingAnchor.constraint(equalTo: trailingAnchor),
          headerView.heightAnchor.constraint(equalToConstant: 44),

          headerDivider.topAnchor.constraint(equalTo: headerView.bottomAnchor),
          headerDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
          headerDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
          headerDivider.heightAnchor.constraint(equalToConstant: 1),

          scrollView.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
          scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
          scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
          scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

          documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
          contentStack.topAnchor.constraint(equalTo: documentView.topAnchor, constant: 14),
          contentStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: 14),
          contentStack.trailingAnchor.constraint(
            equalTo: documentView.trailingAnchor, constant: -14),
          contentStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -14),
        ])
      }

      private func bind() {
        w.objectWillChange
          .receive(on: RunLoop.main)
          .sink { [weak self] _ in
            guard let self, let latest = self.w.item(self.row.id) else { return }
            let previous = self.row
            self.row = latest
            if latest.revision != self.lastRevision {
              self.lastRevision = latest.revision
              self.loadRelated()
              switch self.tab {
              case .outline:
                self.updateOutline()
              case .graph:
                self.rebuildTabContent()
              case .details:
                if latest.name != previous.name || latest.aliases != previous.aliases
                  || latest.properties != previous.properties
                {
                  self.rebuildTabContent()
                } else {
                  self.refreshDetailsText()
                }
              }
            } else if self.tab == .outline {
              self.updateOutline()
            }
          }
          .store(in: &cancellables)

        w.$error
          .receive(on: RunLoop.main)
          .sink { [weak self] message in
            guard let self else { return }
            self.errorLabel.stringValue = message ?? ""
            self.errorLabel.isHidden = message == nil
          }
          .store(in: &cancellables)
      }

      @objc private func tabChanged() {
        if let next = NoteSidebarTab(rawValue: segmented.selectedSegment) {
          tab = next
          rebuildTabContent()
        }
      }

      @objc private func closePressed() {
        if let onClose {
          onClose()
        } else if let window, let parent = window.sheetParent {
          parent.endSheet(window)
        } else {
          window?.close()
        }
      }

      @objc private func savePressed() {
        save(nil)
      }

      private func refreshSaveVisibility() {
        let dirty = hasChanges
        summarySaveButton?.isHidden = !dirty
        headerSaveButton.isHidden = !dirty
      }

      private func updateOutline() {
        outlineView?.update(
          noteID: row.id.uuidString,
          revision: Int64(row.revision),
          bodyText: row.body,
          richBlocks: row.richBlocks,
          document: w.editorDocument(for: row.id),
          typed: row.richDocumentV3
        )
      }

      private func summaryMetaText() -> String {
        var text = row.modified.formatted(date: .abbreviated, time: .shortened)
        if let stats = Writing.statistics(row.body) {
          text += " · \(stats.words) words"
        }
        return text
      }

      private func refreshDetailsText() {
        summaryTitleLabel?.stringValue = row.name
        summaryMetaLabel?.stringValue = summaryMetaText()
      }

      private func rebuildTabContent() {
        appearanceUpdates.removeAll()
        for view in contentStack.arrangedSubviews {
          contentStack.removeArrangedSubview(view)
          view.removeFromSuperview()
        }
        aliasesTextView = nil
        summarySaveButton = nil
        summaryTitleLabel = nil
        summaryMetaLabel = nil

        switch tab {
        case .details:
          buildDetailsTab()
        case .outline:
          buildOutlineTab()
        case .graph:
          buildGraphTab()
        }

        errorLabel.stringValue = w.error ?? ""
        errorLabel.isHidden = w.error == nil
        contentStack.addArrangedSubview(errorLabel)
        errorLabel.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        refreshSaveVisibility()
      }

      private func buildDetailsTab() {
        // Summary card
        let summaryCard = NSView()
        trackBackground(summaryCard) { HaruColors.surfaceBase }
        summaryCard.layer?.cornerRadius = 10
        summaryCard.layer?.borderWidth = 1
        trackBorder(summaryCard) { HaruColors.primaryTone(opacity: 0.07) }
        summaryCard.translatesAutoresizingMaskIntoConstraints = false

        let summaryStack = NSStackView()
        summaryStack.orientation = .vertical
        summaryStack.alignment = .leading
        summaryStack.spacing = 8
        summaryStack.translatesAutoresizingMaskIntoConstraints = false

        let titleRow = NSStackView()
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 6
        titleRow.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(wrappingLabelWithString: row.name)
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        titleLabel.textColor = HaruColors.textPrimary
        titleLabel.maximumNumberOfLines = 2
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summaryTitleLabel = titleLabel

        let saveBtn = NSButton(title: "Save", target: self, action: #selector(savePressed))
        saveBtn.bezelStyle = .rounded
        saveBtn.controlSize = .small
        saveBtn.contentTintColor = Kind.notes.tint
        saveBtn.isHidden = !hasChanges
        summarySaveButton = saveBtn

        titleRow.addArrangedSubview(titleLabel)
        titleRow.addArrangedSubview(NSView())
        titleRow.addArrangedSubview(saveBtn)

        let metaRow = NSStackView()
        metaRow.orientation = .horizontal
        metaRow.alignment = .centerY
        metaRow.spacing = 6

        let clockIcon = NSImageView()
        if let img = NSImage(systemSymbolName: "clock", accessibilityDescription: nil) {
          let config = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .regular)
            .applying(.init(paletteColors: [HaruColors.textSecondary]))
          clockIcon.image = img.withSymbolConfiguration(config)
        }
        let metaLabel = NSTextField(labelWithString: summaryMetaText())
        metaLabel.font = .systemFont(ofSize: 11)
        metaLabel.textColor = HaruColors.textSecondary
        summaryMetaLabel = metaLabel

        metaRow.addArrangedSubview(clockIcon)
        metaRow.addArrangedSubview(metaLabel)

        summaryStack.addArrangedSubview(titleRow)
        titleRow.widthAnchor.constraint(equalTo: summaryStack.widthAnchor).isActive = true
        summaryStack.addArrangedSubview(metaRow)

        summaryCard.addSubview(summaryStack)
        NSLayoutConstraint.activate([
          summaryStack.topAnchor.constraint(equalTo: summaryCard.topAnchor, constant: 12),
          summaryStack.bottomAnchor.constraint(equalTo: summaryCard.bottomAnchor, constant: -12),
          summaryStack.leadingAnchor.constraint(equalTo: summaryCard.leadingAnchor, constant: 12),
          summaryStack.trailingAnchor.constraint(
            equalTo: summaryCard.trailingAnchor, constant: -12),
        ])
        contentStack.addArrangedSubview(summaryCard)
        summaryCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        // Aliases section
        let aliasHeading = NSTextField(labelWithString: "Aliases")
        aliasHeading.font = HaruTypography.sectionCaption
        aliasHeading.textColor = HaruColors.textSecondary
        contentStack.addArrangedSubview(aliasHeading)

        let aliasScroll = NSScrollView()
        aliasScroll.hasVerticalScroller = true
        aliasScroll.drawsBackground = true
        aliasScroll.backgroundColor = HaruColors.surfaceBase
        trackBackground(aliasScroll) { HaruColors.surfaceBase }
        aliasScroll.layer?.cornerRadius = 8
        aliasScroll.layer?.borderWidth = 0.75
        trackBorder(aliasScroll) { HaruColors.borderSubtle }
        aliasScroll.translatesAutoresizingMaskIntoConstraints = false

        let textView = NSTextView()
        textView.string = draft.aliases
        textView.font = .systemFont(ofSize: 13)
        textView.textColor = HaruColors.textPrimary
        textView.drawsBackground = false
        textView.isRichText = false
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = self
        textView.setAccessibilityLabel("Aliases")
        aliasScroll.documentView = textView
        aliasesTextView = textView

        contentStack.addArrangedSubview(aliasScroll)
        NSLayoutConstraint.activate([
          aliasScroll.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
          aliasScroll.heightAnchor.constraint(equalToConstant: 64),
        ])

        // Properties section
        let propHeader = NSStackView()
        propHeader.orientation = .horizontal
        propHeader.alignment = .centerY
        propHeader.translatesAutoresizingMaskIntoConstraints = false

        let propTitle = NSTextField(labelWithString: "Properties")
        propTitle.font = HaruTypography.sectionCaption
        propTitle.textColor = HaruColors.textSecondary

        let addBtn = ClosureButton(title: "Add", symbol: "plus") { [weak self] in
          guard let self else { return }
          self.draft.properties.append(NoteProperty())
          self.rebuildTabContent()
        }
        addBtn.toolTip = String(localized: "Add")

        propHeader.addArrangedSubview(propTitle)
        propHeader.addArrangedSubview(NSView())
        propHeader.addArrangedSubview(addBtn)
        contentStack.addArrangedSubview(propHeader)
        propHeader.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        if draft.properties.isEmpty {
          let empty = NSTextField(labelWithString: "No custom properties yet.")
          empty.font = HaruTypography.supporting
          empty.textColor = HaruColors.textTertiary
          contentStack.addArrangedSubview(empty)
        } else {
          let noteCandidates = w.items.filter { $0.id != row.id && !$0.trashed }
          for index in draft.properties.indices {
            let card = makePropertyCard(at: index, noteCandidates: noteCandidates)
            contentStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
          }
        }
      }

      private func makePropertyCard(at index: Int, noteCandidates: [Note]) -> NSView {
        let prop = draft.properties[index]
        let propID = prop.id

        let card = NSView()
        trackBackground(card) { HaruColors.surfaceBase }
        card.layer?.cornerRadius = 8
        card.layer?.borderWidth = 0.75
        trackBorder(card) { HaruColors.borderSubtle }
        card.translatesAutoresizingMaskIntoConstraints = false

        let vStack = NSStackView()
        vStack.orientation = .vertical
        vStack.alignment = .leading
        vStack.spacing = 6
        vStack.translatesAutoresizingMaskIntoConstraints = false

        let topRow = NSStackView()
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 6
        topRow.translatesAutoresizingMaskIntoConstraints = false

        let nameField = ClosureTextField(text: prop.name, placeholder: "Name") { [weak self] text in
          guard let self, let idx = self.draft.properties.firstIndex(where: { $0.id == propID })
          else { return }
          self.draft.properties[idx].name = text
          self.refreshSaveVisibility()
        }
        nameField.setAccessibilityLabel("Property name")

        let typePopup = ClosurePopUpButton(
          items: propertyTypeOptions.map(\.title),
          selectedIndex: propertyTypeOptions.firstIndex(where: { $0.id == prop.kind }) ?? 0
        ) { [weak self] selected in
          guard let self, propertyTypeOptions.indices.contains(selected),
            let idx = self.draft.properties.firstIndex(where: { $0.id == propID })
          else { return }
          let nextKind = propertyTypeOptions[selected].id
          if self.draft.properties[idx].kind != nextKind {
            self.draft.properties[idx].kind = nextKind
            self.draft.properties[idx].value = ""
            self.rebuildTabContent()
          }
        }
        typePopup.controlSize = .small
        typePopup.setAccessibilityLabel("Type")

        let removeBtn = ClosureButton(title: "", symbol: "minus.circle") { [weak self] in
          guard let self else { return }
          self.draft.properties.removeAll { $0.id == propID }
          self.rebuildTabContent()
        }
        removeBtn.toolTip = "Remove property"
        removeBtn.setAccessibilityLabel("Remove property")

        topRow.addArrangedSubview(nameField)
        topRow.addArrangedSubview(typePopup)
        topRow.addArrangedSubview(removeBtn)

        vStack.addArrangedSubview(topRow)
        topRow.widthAnchor.constraint(equalTo: vStack.widthAnchor).isActive = true

        if prop.kind == "reference" {
          let titles = ["Choose a note…"] + noteCandidates.map(\.name)
          let selectedIndex =
            noteCandidates.firstIndex(where: { $0.id.uuidString == prop.value }).map { $0 + 1 } ?? 0
          let refPopup = ClosurePopUpButton(items: titles, selectedIndex: selectedIndex) {
            [weak self] selected in
            guard let self, let idx = self.draft.properties.firstIndex(where: { $0.id == propID })
            else { return }
            self.draft.properties[idx].value =
              selected > 0 && selected - 1 < noteCandidates.count
              ? noteCandidates[selected - 1].id.uuidString : ""
            self.refreshSaveVisibility()
          }
          refPopup.controlSize = .small
          refPopup.setAccessibilityLabel("Referenced note")
          vStack.addArrangedSubview(refPopup)
          refPopup.widthAnchor.constraint(equalTo: vStack.widthAnchor).isActive = true
        } else if prop.kind == "date" {
          let dateRow = NSStackView()
          dateRow.orientation = .horizontal
          dateRow.alignment = .centerY
          dateRow.spacing = 6
          dateRow.translatesAutoresizingMaskIntoConstraints = false

          let dateField = ClosureTextField(text: prop.value, placeholder: "YYYY-MM-DD") {
            [weak self] text in
            guard let self, let idx = self.draft.properties.firstIndex(where: { $0.id == propID })
            else { return }
            self.draft.properties[idx].value = text
            self.refreshSaveVisibility()
          }

          let picker = ClosureDatePicker(
            date: HaruDateInputParser.parse(prop.value) ?? Date()
          ) { [weak self] date in
            guard let self, let idx = self.draft.properties.firstIndex(where: { $0.id == propID })
            else { return }
            let formatted = formatISODate(date)
            self.draft.properties[idx].value = formatted
            dateField.stringValue = formatted
            self.refreshSaveVisibility()
          }
          picker.controlSize = .small

          dateRow.addArrangedSubview(dateField)
          dateRow.addArrangedSubview(picker)
          vStack.addArrangedSubview(dateRow)
          dateRow.widthAnchor.constraint(equalTo: vStack.widthAnchor).isActive = true
        } else {
          let valueField = ClosureTextField(
            text: prop.value,
            placeholder: prop.kind == "number" ? "0" : "Value"
          ) { [weak self] text in
            guard let self, let idx = self.draft.properties.firstIndex(where: { $0.id == propID })
            else { return }
            self.draft.properties[idx].value = text
            self.refreshSaveVisibility()
          }
          valueField.setAccessibilityLabel(prop.name.isEmpty ? "Value" : prop.name)
          vStack.addArrangedSubview(valueField)
          valueField.widthAnchor.constraint(equalTo: vStack.widthAnchor).isActive = true
        }

        card.addSubview(vStack)
        NSLayoutConstraint.activate([
          vStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
          vStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
          vStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
          vStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
        ])
        return card
      }

      private func buildOutlineTab() {
        let nav = OutlineNavigatorView(
          noteID: row.id.uuidString,
          revision: Int64(row.revision),
          bodyText: row.body,
          richBlocks: row.richBlocks,
          document: w.editorDocument(for: row.id),
          typed: row.richDocumentV3,
          onJumpToOffset: { [weak self] offset in
            guard let self else { return }
            if let onJumpToOffset = self.onJumpToOffset {
              onJumpToOffset(offset)
            } else {
              NotificationCenter.default.post(
                name: .haruOutlineJumpToOffset,
                object: nil,
                userInfo: ["noteID": self.row.id.uuidString, "offset": offset]
              )
            }
          },
          onApplyBody: { [weak self] updatedBody, blocks, payload in
            guard let self else { return }
            guard let payload, let blocks else {
              self.w.error = "The outline edit could not be converted to a V3 document."
              return
            }
            var copy = self.row
            copy.body = updatedBody
            var start = 0
            copy.embeds = blocks.blocks.flatMap { block -> [DocumentEmbed] in
              defer { start += block.text.utf16.count }
              return block.objects.compactMap { object in
                object.attachment.map { DocumentEmbed(offset: start + object.offset, id: $0) }
              }
            }
            copy.richBlocks = blocks
            copy.richVersion = .v3
            copy.richDocumentV3 = payload
            self.w.save(copy)
          }
        )
        outlineView = nav
        contentStack.addArrangedSubview(nav)
        nav.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
      }

      private func buildGraphTab() {
        let openGraph = RelationshipRow(
          destination: .init(
            label: "Open connection graph",
            title: "Open connection graph",
            symbol: "point.3.connected.trianglepath.dotted",
            tint: Kind.notes.tint
          ) { [weak self] in
            self?.presentGraphSheet()
          }
        )
        contentStack.addArrangedSubview(openGraph)
        openGraph.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        if draft.related.incoming.isEmpty && draft.related.outgoing.isEmpty
          && draft.related.mentions.isEmpty && draft.related.duplicates.isEmpty
        {
          let empty = NSTextField(
            wrappingLabelWithString: "Link notes with [[ to see backlinks and references here.")
          empty.font = .systemFont(ofSize: 11.5)
          empty.textColor = HaruColors.textSecondary
          contentStack.addArrangedSubview(empty)
          empty.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }

        addRelatedSection("Backlinks", icon: "arrow.down.left", ids: draft.related.incoming)
        addRelatedSection("Referenced notes", icon: "arrow.up.right", ids: draft.related.outgoing)
        addRelatedSection(
          "Unlinked mentions", icon: "text.magnifyingglass", ids: draft.related.mentions)
        addRelatedSection("Duplicate notes", icon: "doc.on.doc", ids: draft.related.duplicates)
      }

      private func addRelatedSection(_ title: String, icon: String, ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 11, weight: .semibold)
        heading.textColor = HaruColors.textSecondary
        contentStack.addArrangedSubview(heading)

        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 4
        list.translatesAutoresizingMaskIntoConstraints = false

        for noteID in ids {
          guard let note = w.item(noteID) else { continue }
          let relRow = RelationshipRow(
            destination: .init(
              label: note.name, title: note.name, symbol: icon, tint: Kind.notes.tint
            ) { [weak self] in
              self?.save(note)
            }
          )
          list.addArrangedSubview(relRow)
          relRow.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
        contentStack.addArrangedSubview(list)
        list.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
      }

      private func presentGraphSheet() {
        guard let hostWindow = window else { return }
        let controller = GraphSheet(w: w, focus: row.id, projection: .backlinks)
        let sheet = NSWindow(contentViewController: controller)
        sheet.isReleasedWhenClosed = false
        if controller.preferredContentSize.width > 0 {
          sheet.setContentSize(controller.preferredContentSize)
        }
        hostWindow.beginSheet(sheet) { _ in }
      }

      private func loadRelated() {
        do {
          let req = try Storage.Request(.notes, .related(id: row.id.uuidString))
          draft.related =
            try Storage.perform(req, as: NoteRelations.self).rows?.first ?? NoteRelations()
        } catch {
          w.error = error.localizedDescription
        }
      }

      private func save(_ next: Note?) {
        do {
          if hasChanges {
            guard w.organize([row], "metadata", data: try draft.encoded()) else { return }
          }
          if onClose == nil { closePressed() }
          if let next { w.reveal(next) }
        } catch {
          w.error = error.localizedDescription
        }
      }

      func textDidChange(_ notification: Notification) {
        if let tv = aliasesTextView {
          draft.aliases = tv.string
          refreshSaveVisibility()
        }
      }

      private final class ClosureButton: NSButton {
        private let perform: () -> Void
        init(title: String, symbol: String? = nil, perform: @escaping () -> Void) {
          self.perform = perform
          super.init(frame: .zero)
          self.title = title
          isBordered = false
          bezelStyle = .regularSquare
          if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
          {
            image = img
            imagePosition = title.isEmpty ? .imageOnly : .imageLeading
          }
          target = self
          action = #selector(clicked)
        }
        required init?(coder: NSCoder) { nil }
        @objc private func clicked() { perform() }
      }

      private final class ClosureTextField: NSTextField, NSTextFieldDelegate {
        private let onChange: (String) -> Void
        init(text: String, placeholder: String, onChange: @escaping (String) -> Void) {
          self.onChange = onChange
          super.init(frame: .zero)
          stringValue = text
          placeholderString = placeholder
          font = HaruTypography.compactControl
          isBezeled = true
          bezelStyle = .roundedBezel
          delegate = self
        }
        required init?(coder: NSCoder) { nil }
        func controlTextDidChange(_ obj: Notification) {
          onChange(stringValue)
        }
      }

      private final class ClosurePopUpButton: NSPopUpButton {
        private let onSelect: (Int) -> Void
        init(items: [String], selectedIndex: Int, onSelect: @escaping (Int) -> Void) {
          self.onSelect = onSelect
          super.init(frame: .zero, pullsDown: false)
          addItems(withTitles: items)
          if selectedIndex >= 0 && selectedIndex < items.count {
            selectItem(at: selectedIndex)
          }
          target = self
          action = #selector(changed)
        }
        required init?(coder: NSCoder) { nil }
        @objc private func changed() { onSelect(indexOfSelectedItem) }
      }

      private final class ClosureDatePicker: NSDatePicker {
        private let onChange: (Date) -> Void
        init(date: Date, onChange: @escaping (Date) -> Void) {
          self.onChange = onChange
          super.init(frame: .zero)
          datePickerStyle = .textFieldAndStepper
          datePickerElements = .yearMonthDay
          dateValue = date
          target = self
          action = #selector(changed)
        }
        required init?(coder: NSCoder) { nil }
        @objc private func changed() { onChange(dateValue) }
      }
    }
  #else
    final class NoteInspector: UIViewController, UITextViewDelegate {
      private let w: Notebook
      private var row: Note
      private let onClose: (() -> Void)?
      private let onJumpToOffset: ((Int) -> Void)?

      private let draft: MetadataDraft
      private var selectedTab: NoteSidebarTab = .details
      private var lastRevision: Int
      private var cancellables = Set<AnyCancellable>()

      private let segmented = UISegmentedControl(items: NoteSidebarTab.allCases.map(\.title))
      private let scrollView = UIScrollView()
      private let contentStack = UIStackView()
      private let errorLabel = UILabel()
      private var aliasesTextView: UITextView?
      private var aliasesPlaceholder: UILabel?
      private var summarySaveButton: UIButton?
      private var outlineView: OutlineNavigatorView?
      private weak var summaryTitleLabel: UILabel?
      private weak var summaryMetaLabel: UILabel?

      init(
        w: Notebook,
        row: Note,
        onClose: (() -> Void)? = nil,
        onJumpToOffset: ((Int) -> Void)? = nil
      ) {
        self.w = w
        self.row = row
        self.onClose = onClose
        self.onJumpToOffset = onJumpToOffset
        self.draft = MetadataDraft(row)
        self.lastRevision = row.revision
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "Note details")
      }

      required init?(coder: NSCoder) { nil }

      private var hasChanges: Bool {
        draft.properties != (row.properties ?? [])
          || draft.aliases != (row.aliases ?? []).joined(separator: "\n")
      }

      override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HaruColors.surfaceSidebar
        view.tintColor = Kind.notes.tint

        navigationItem.leftBarButtonItem = UIBarButtonItem(
          title: String(localized: "Close"), style: .plain, target: self,
          action: #selector(closePressed))

        segmented.selectedSegmentIndex = selectedTab.rawValue
        segmented.addTarget(self, action: #selector(tabChanged), for: .valueChanged)
        segmented.translatesAutoresizingMaskIntoConstraints = false

        let divider = UIView()
        divider.backgroundColor = HaruColors.divider
        divider.translatesAutoresizingMaskIntoConstraints = false

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .interactive

        contentStack.axis = .vertical
        contentStack.alignment = .fill
        contentStack.spacing = 14
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        errorLabel.font = .preferredFont(forTextStyle: .caption1)
        errorLabel.textColor = HaruColors.validationError
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true

        scrollView.addSubview(contentStack)
        view.addSubview(segmented)
        view.addSubview(divider)
        view.addSubview(scrollView)

        NSLayoutConstraint.activate([
          segmented.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
          segmented.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
          segmented.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),

          divider.topAnchor.constraint(equalTo: segmented.bottomAnchor, constant: 10),
          divider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
          divider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
          divider.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),

          scrollView.topAnchor.constraint(equalTo: divider.bottomAnchor),
          scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
          scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
          scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

          contentStack.topAnchor.constraint(
            equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 14),
          contentStack.bottomAnchor.constraint(
            equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -14),
          contentStack.leadingAnchor.constraint(
            equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 14),
          contentStack.trailingAnchor.constraint(
            equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -14),
          contentStack.widthAnchor.constraint(
            equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -28),
        ])

        bind()
        loadRelated()
        rebuildTabContent()
      }

      private func bind() {
        w.objectWillChange
          .receive(on: RunLoop.main)
          .sink { [weak self] _ in
            guard let self, let latest = self.w.item(self.row.id) else { return }
            let previous = self.row
            self.row = latest
            if latest.revision != self.lastRevision {
              self.lastRevision = latest.revision
              self.loadRelated()
              switch self.selectedTab {
              case .outline:
                self.updateOutline()
              case .graph:
                self.rebuildTabContent()
              case .details:
                if latest.name != previous.name || latest.aliases != previous.aliases
                  || latest.properties != previous.properties
                {
                  self.rebuildTabContent()
                } else {
                  self.refreshDetailsText()
                }
              }
            } else if self.selectedTab == .outline {
              self.updateOutline()
            }
          }
          .store(in: &cancellables)

        w.$error
          .receive(on: RunLoop.main)
          .sink { [weak self] message in
            guard let self else { return }
            self.errorLabel.text = message
            self.errorLabel.isHidden = message == nil
          }
          .store(in: &cancellables)
      }

      @objc private func tabChanged() {
        if let next = NoteSidebarTab(rawValue: segmented.selectedSegmentIndex) {
          selectedTab = next
          rebuildTabContent()
        }
      }

      @objc private func closePressed() {
        if let onClose {
          onClose()
        } else {
          dismiss(animated: true)
        }
      }

      @objc private func savePressed() {
        save(nil)
      }

      private func refreshSaveVisibility() {
        let dirty = hasChanges
        summarySaveButton?.isHidden = !dirty
        navigationItem.rightBarButtonItem =
          dirty
          ? UIBarButtonItem(
            title: String(localized: "Save"), style: .done, target: self,
            action: #selector(savePressed))
          : nil
      }

      private func updateOutline() {
        outlineView?.update(
          noteID: row.id.uuidString,
          revision: Int64(row.revision),
          bodyText: row.body,
          richBlocks: row.richBlocks,
          document: w.editorDocument(for: row.id),
          typed: row.richDocumentV3
        )
      }

      private func summaryMetaText() -> String {
        var text = row.modified.formatted(date: .abbreviated, time: .shortened)
        if let stats = Writing.statistics(row.body) {
          text += " · \(stats.words) words"
        }
        return text
      }

      private func refreshDetailsText() {
        summaryTitleLabel?.text = row.name
        summaryMetaLabel?.text = summaryMetaText()
      }

      private func rebuildTabContent() {
        for view in contentStack.arrangedSubviews {
          contentStack.removeArrangedSubview(view)
          view.removeFromSuperview()
        }
        aliasesTextView = nil
        aliasesPlaceholder = nil
        summarySaveButton = nil
        summaryTitleLabel = nil
        summaryMetaLabel = nil

        switch selectedTab {
        case .details:
          buildDetailsTab()
        case .outline:
          buildOutlineTab()
        case .graph:
          buildGraphTab()
        }

        errorLabel.text = w.error
        errorLabel.isHidden = w.error == nil
        contentStack.addArrangedSubview(errorLabel)
        refreshSaveVisibility()
      }

      private func buildDetailsTab() {
        // Summary card
        let summaryCard = UIView()
        summaryCard.backgroundColor = HaruColors.surfaceBase
        summaryCard.layer.cornerRadius = 10
        summaryCard.layer.borderWidth = 1
        summaryCard.layer.borderColor = HaruColors.primaryTone(opacity: 0.07).cgColor

        let summaryStack = UIStackView()
        summaryStack.axis = .vertical
        summaryStack.alignment = .fill
        summaryStack.spacing = 8
        summaryStack.translatesAutoresizingMaskIntoConstraints = false

        let titleRow = UIStackView()
        titleRow.axis = .horizontal
        titleRow.alignment = .center
        titleRow.spacing = 6

        let titleLabel = UILabel()
        titleLabel.text = row.name
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.textColor = HaruColors.textPrimary
        titleLabel.numberOfLines = 2
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summaryTitleLabel = titleLabel

        var saveConfig = UIButton.Configuration.filled()
        saveConfig.title = "Save"
        saveConfig.baseBackgroundColor = Kind.notes.tint
        saveConfig.cornerStyle = .medium
        saveConfig.buttonSize = .small
        let saveBtn = UIButton(
          configuration: saveConfig,
          primaryAction: UIAction { [weak self] _ in self?.save(nil) })
        saveBtn.isHidden = !hasChanges
        saveBtn.setContentHuggingPriority(.required, for: .horizontal)
        summarySaveButton = saveBtn

        titleRow.addArrangedSubview(titleLabel)
        titleRow.addArrangedSubview(saveBtn)

        let metaRow = UIStackView()
        metaRow.axis = .horizontal
        metaRow.alignment = .center
        metaRow.spacing = 6

        let clockIcon = UIImageView(
          image: UIImage(
            systemName: "clock",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1)))
        clockIcon.tintColor = HaruColors.textSecondary
        clockIcon.setContentHuggingPriority(.required, for: .horizontal)

        let metaLabel = UILabel()
        metaLabel.text = summaryMetaText()
        metaLabel.font = .preferredFont(forTextStyle: .caption1)
        metaLabel.textColor = HaruColors.textSecondary
        summaryMetaLabel = metaLabel

        metaRow.addArrangedSubview(clockIcon)
        metaRow.addArrangedSubview(metaLabel)

        summaryStack.addArrangedSubview(titleRow)
        summaryStack.addArrangedSubview(metaRow)
        summaryCard.addSubview(summaryStack)
        NSLayoutConstraint.activate([
          summaryStack.topAnchor.constraint(equalTo: summaryCard.topAnchor, constant: 12),
          summaryStack.bottomAnchor.constraint(equalTo: summaryCard.bottomAnchor, constant: -12),
          summaryStack.leadingAnchor.constraint(equalTo: summaryCard.leadingAnchor, constant: 12),
          summaryStack.trailingAnchor.constraint(
            equalTo: summaryCard.trailingAnchor, constant: -12),
        ])
        contentStack.addArrangedSubview(summaryCard)

        // Aliases section
        let aliasHeading = UILabel()
        aliasHeading.text = "Aliases"
        aliasHeading.font = HaruTypography.sectionCaption
        aliasHeading.textColor = HaruColors.textSecondary
        contentStack.addArrangedSubview(aliasHeading)

        let aliasContainer = UIView()
        aliasContainer.backgroundColor = HaruColors.surfaceBase
        aliasContainer.layer.cornerRadius = 8
        aliasContainer.layer.borderWidth = 0.75
        aliasContainer.layer.borderColor = HaruColors.borderSubtle.cgColor

        let textView = UITextView()
        textView.text = draft.aliases
        textView.font = .preferredFont(forTextStyle: .callout)
        textView.textColor = HaruColors.textPrimary
        textView.backgroundColor = .clear
        textView.delegate = self
        textView.accessibilityLabel = "Aliases"
        textView.translatesAutoresizingMaskIntoConstraints = false
        aliasesTextView = textView

        let placeholder = UILabel()
        placeholder.text = "One name per line"
        placeholder.font = .preferredFont(forTextStyle: .callout)
        placeholder.textColor = HaruColors.textTertiary
        placeholder.isHidden = !draft.aliases.isEmpty
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        aliasesPlaceholder = placeholder

        aliasContainer.addSubview(textView)
        aliasContainer.addSubview(placeholder)
        NSLayoutConstraint.activate([
          textView.topAnchor.constraint(equalTo: aliasContainer.topAnchor, constant: 4),
          textView.bottomAnchor.constraint(equalTo: aliasContainer.bottomAnchor, constant: -4),
          textView.leadingAnchor.constraint(equalTo: aliasContainer.leadingAnchor, constant: 6),
          textView.trailingAnchor.constraint(equalTo: aliasContainer.trailingAnchor, constant: -6),
          textView.heightAnchor.constraint(greaterThanOrEqualToConstant: 72),
          placeholder.topAnchor.constraint(equalTo: textView.topAnchor, constant: 8),
          placeholder.leadingAnchor.constraint(equalTo: textView.leadingAnchor, constant: 5),
        ])
        contentStack.addArrangedSubview(aliasContainer)

        // Properties section
        let propHeader = UIStackView()
        propHeader.axis = .horizontal
        propHeader.alignment = .center

        let propTitle = UILabel()
        propTitle.text = "Properties"
        propTitle.font = HaruTypography.sectionCaption
        propTitle.textColor = HaruColors.textSecondary

        let addBtn = UIButton(
          type: .system,
          primaryAction: UIAction(
            title: "Add",
            image: UIImage(systemName: "plus")
          ) { [weak self] _ in
            guard let self else { return }
            self.draft.properties.append(NoteProperty())
            self.rebuildTabContent()
          })
        addBtn.setContentHuggingPriority(.required, for: .horizontal)

        propHeader.addArrangedSubview(propTitle)
        propHeader.addArrangedSubview(addBtn)
        contentStack.addArrangedSubview(propHeader)

        if draft.properties.isEmpty {
          let empty = UILabel()
          empty.text = "No custom properties yet."
          empty.font = HaruTypography.supporting
          empty.textColor = HaruColors.textTertiary
          contentStack.addArrangedSubview(empty)
        } else {
          let noteCandidates = w.items.filter { $0.id != row.id && !$0.trashed }
          for index in draft.properties.indices {
            contentStack.addArrangedSubview(
              makePropertyCard(at: index, noteCandidates: noteCandidates))
          }
        }
      }

      private func makePropertyCard(at index: Int, noteCandidates: [Note]) -> UIView {
        let prop = draft.properties[index]
        let propID = prop.id

        let card = UIView()
        card.backgroundColor = HaruColors.surfaceBase
        card.layer.cornerRadius = 8
        card.layer.borderWidth = 0.75
        card.layer.borderColor = HaruColors.borderSubtle.cgColor

        let vStack = UIStackView()
        vStack.axis = .vertical
        vStack.alignment = .fill
        vStack.spacing = 8
        vStack.translatesAutoresizingMaskIntoConstraints = false

        let topRow = UIStackView()
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 6

        let nameField = UITextField()
        nameField.text = prop.name
        nameField.placeholder = "Name"
        nameField.font = HaruTypography.input
        nameField.borderStyle = .roundedRect
        nameField.accessibilityLabel = "Property name"
        nameField.addAction(
          UIAction { [weak self, weak nameField] _ in
            guard let self, let idx = self.draft.properties.firstIndex(where: { $0.id == propID })
            else { return }
            self.draft.properties[idx].name = nameField?.text ?? ""
            self.refreshSaveVisibility()
          }, for: .editingChanged)

        let typeBtn = UIButton(type: .system)
        var typeConfig = UIButton.Configuration.tinted()
        let currentType =
          propertyTypeOptions.first(where: { $0.id == prop.kind }) ?? propertyTypeOptions[0]
        typeConfig.title = currentType.title
        typeConfig.buttonSize = .small
        typeBtn.configuration = typeConfig
        typeBtn.showsMenuAsPrimaryAction = true
        typeBtn.menu = UIMenu(
          children: propertyTypeOptions.map { option in
            UIAction(
              title: option.title,
              image: UIImage(systemName: option.symbol),
              state: option.id == prop.kind ? .on : .off
            ) { [weak self] _ in
              guard let self, let idx = self.draft.properties.firstIndex(where: { $0.id == propID })
              else { return }
              if self.draft.properties[idx].kind != option.id {
                self.draft.properties[idx].kind = option.id
                self.draft.properties[idx].value = ""
                self.rebuildTabContent()
              }
            }
          })
        typeBtn.setContentHuggingPriority(.required, for: .horizontal)

        let removeBtn = UIButton(
          type: .system,
          primaryAction: UIAction(image: UIImage(systemName: "minus.circle")) { [weak self] _ in
            guard let self else { return }
            self.draft.properties.removeAll { $0.id == propID }
            self.rebuildTabContent()
          })
        removeBtn.accessibilityLabel = "Remove property"
        removeBtn.setContentHuggingPriority(.required, for: .horizontal)

        topRow.addArrangedSubview(nameField)
        topRow.addArrangedSubview(typeBtn)
        topRow.addArrangedSubview(removeBtn)
        vStack.addArrangedSubview(topRow)

        if prop.kind == "reference" {
          let refBtn = UIButton(type: .system)
          var refConfig = UIButton.Configuration.tinted()
          let selectedNote = noteCandidates.first(where: { $0.id.uuidString == prop.value })
          refConfig.title = selectedNote?.name ?? "Choose a note…"
          refConfig.image = UIImage(systemName: "doc.text")
          refConfig.imagePadding = 6
          refBtn.configuration = refConfig
          refBtn.contentHorizontalAlignment = .leading
          refBtn.showsMenuAsPrimaryAction = true
          var menuItems: [UIAction] = noteCandidates.map { note in
            UIAction(
              title: note.name,
              state: note.id.uuidString == prop.value ? .on : .off
            ) { [weak self] _ in
              guard let self, let idx = self.draft.properties.firstIndex(where: { $0.id == propID })
              else { return }
              self.draft.properties[idx].value = note.id.uuidString
              self.rebuildTabContent()
            }
          }
          if !prop.value.isEmpty {
            menuItems.insert(
              UIAction(title: "Clear", attributes: .destructive) { [weak self] _ in
                guard let self,
                  let idx = self.draft.properties.firstIndex(where: { $0.id == propID })
                else { return }
                self.draft.properties[idx].value = ""
                self.rebuildTabContent()
              }, at: 0)
          }
          refBtn.menu = UIMenu(children: menuItems)
          vStack.addArrangedSubview(refBtn)
        } else if prop.kind == "date" {
          let dateRow = UIStackView()
          dateRow.axis = .horizontal
          dateRow.alignment = .center
          dateRow.spacing = 8

          let picker = UIDatePicker()
          picker.datePickerMode = .date
          picker.preferredDatePickerStyle = .compact
          if let parsed = HaruDateInputParser.parse(prop.value) {
            picker.date = parsed
          }
          picker.addAction(
            UIAction { [weak self, weak picker] _ in
              guard let self, let picker,
                let idx = self.draft.properties.firstIndex(where: { $0.id == propID })
              else { return }
              self.draft.properties[idx].value = formatISODate(picker.date)
              self.refreshSaveVisibility()
            }, for: .valueChanged)

          let clearBtn = UIButton(
            type: .system,
            primaryAction: UIAction(title: "Clear") { [weak self] _ in
              guard let self, let idx = self.draft.properties.firstIndex(where: { $0.id == propID })
              else { return }
              self.draft.properties[idx].value = ""
              self.rebuildTabContent()
            })
          clearBtn.isHidden = prop.value.isEmpty

          dateRow.addArrangedSubview(picker)
          dateRow.addArrangedSubview(UIView())
          dateRow.addArrangedSubview(clearBtn)
          vStack.addArrangedSubview(dateRow)
        } else {
          let valueField = UITextField()
          valueField.text = prop.value
          valueField.placeholder = prop.kind == "number" ? "0" : "Value"
          valueField.font = HaruTypography.input
          valueField.borderStyle = .roundedRect
          valueField.keyboardType = prop.kind == "number" ? .decimalPad : .default
          valueField.accessibilityLabel = prop.name.isEmpty ? "Value" : prop.name
          valueField.addAction(
            UIAction { [weak self, weak valueField] _ in
              guard let self, let idx = self.draft.properties.firstIndex(where: { $0.id == propID })
              else { return }
              self.draft.properties[idx].value = valueField?.text ?? ""
              self.refreshSaveVisibility()
            }, for: .editingChanged)
          vStack.addArrangedSubview(valueField)
        }

        card.addSubview(vStack)
        NSLayoutConstraint.activate([
          vStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
          vStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
          vStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
          vStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
        ])
        return card
      }

      private func buildOutlineTab() {
        let nav = OutlineNavigatorView(
          noteID: row.id.uuidString,
          revision: Int64(row.revision),
          bodyText: row.body,
          richBlocks: row.richBlocks,
          document: w.editorDocument(for: row.id),
          typed: row.richDocumentV3,
          onJumpToOffset: { [weak self] offset in
            guard let self else { return }
            if let onJumpToOffset = self.onJumpToOffset {
              onJumpToOffset(offset)
            } else {
              NotificationCenter.default.post(
                name: .haruOutlineJumpToOffset,
                object: nil,
                userInfo: ["noteID": self.row.id.uuidString, "offset": offset]
              )
            }
          },
          onApplyBody: { [weak self] updatedBody, blocks, payload in
            guard let self else { return }
            guard let payload, let blocks else {
              self.w.error = "The outline edit could not be converted to a V3 document."
              return
            }
            var copy = self.row
            copy.body = updatedBody
            var start = 0
            copy.embeds = blocks.blocks.flatMap { block -> [DocumentEmbed] in
              defer { start += block.text.utf16.count }
              return block.objects.compactMap { object in
                object.attachment.map { DocumentEmbed(offset: start + object.offset, id: $0) }
              }
            }
            copy.richBlocks = blocks
            copy.richVersion = .v3
            copy.richDocumentV3 = payload
            self.w.save(copy)
          }
        )
        outlineView = nav
        contentStack.addArrangedSubview(nav)
      }

      private func buildGraphTab() {
        let openGraph = RelationshipRow(
          destination: .init(
            label: "Open connection graph",
            title: "Open connection graph",
            symbol: "point.3.connected.trianglepath.dotted",
            tint: Kind.notes.tint
          ) { [weak self] in
            guard let self else { return }
            let sheet = UINavigationController(
              rootViewController: GraphSheet(w: self.w, focus: self.row.id, projection: .backlinks)
            )
            self.present(sheet, animated: true)
          }
        )
        contentStack.addArrangedSubview(openGraph)

        if draft.related.incoming.isEmpty && draft.related.outgoing.isEmpty
          && draft.related.mentions.isEmpty && draft.related.duplicates.isEmpty
        {
          let empty = UILabel()
          empty.text = "Link notes with [[ to see backlinks and references here."
          empty.font = .preferredFont(forTextStyle: .caption1)
          empty.textColor = HaruColors.textSecondary
          empty.numberOfLines = 0
          contentStack.addArrangedSubview(empty)
        }

        addRelatedSection("Backlinks", icon: "arrow.down.left", ids: draft.related.incoming)
        addRelatedSection("Referenced notes", icon: "arrow.up.right", ids: draft.related.outgoing)
        addRelatedSection(
          "Unlinked mentions", icon: "text.magnifyingglass", ids: draft.related.mentions)
        addRelatedSection("Duplicate notes", icon: "doc.on.doc", ids: draft.related.duplicates)
      }

      private func addRelatedSection(_ title: String, icon: String, ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let heading = UILabel()
        heading.text = title
        heading.font = .preferredFont(forTextStyle: .caption1)
        heading.textColor = HaruColors.textSecondary
        contentStack.addArrangedSubview(heading)

        let list = UIStackView()
        list.axis = .vertical
        list.alignment = .fill
        list.spacing = 4
        for noteID in ids {
          guard let note = w.item(noteID) else { continue }
          list.addArrangedSubview(
            RelationshipRow(
              destination: .init(
                label: note.name, title: note.name, symbol: icon, tint: Kind.notes.tint
              ) { [weak self] in
                self?.save(note)
              }
            ))
        }
        contentStack.addArrangedSubview(list)
      }

      private func loadRelated() {
        do {
          let req = try Storage.Request(.notes, .related(id: row.id.uuidString))
          draft.related =
            try Storage.perform(req, as: NoteRelations.self).rows?.first ?? NoteRelations()
        } catch {
          w.error = error.localizedDescription
        }
      }

      private func save(_ next: Note?) {
        do {
          if hasChanges {
            guard w.organize([row], "metadata", data: try draft.encoded()) else { return }
          }
          if onClose == nil { dismiss(animated: true) }
          if let next { w.reveal(next) }
        } catch {
          w.error = error.localizedDescription
        }
      }

      func textViewDidChange(_ textView: UITextView) {
        draft.aliases = textView.text ?? ""
        aliasesPlaceholder?.isHidden = !draft.aliases.isEmpty
        refreshSaveVisibility()
      }
    }
  #endif
#endif
