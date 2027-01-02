#if JOURNAL
  import Combine
  import CoreLocation
  import MapKit
  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  // MARK: - Shared Helpers

  #if os(macOS)
    private final class FlippedPanelView: NSView {
      override var isFlipped: Bool { true }
      var backgroundFill: NSColor = HaruColors.surfacePopover {
        didSet { needsDisplay = true }
      }
      override func draw(_ dirtyRect: NSRect) {
        backgroundFill.setFill()
        dirtyRect.fill()
      }
    }

    private final class PickerChipButton: NSButton {
      var onTap: (() -> Void)?
      var selectedChip = false { didSet { needsDisplay = true } }
      private var hovered = false
      private var tracking: NSTrackingArea?

      init(title: String, selected: Bool, onTap: @escaping () -> Void) {
        self.selectedChip = selected
        self.onTap = onTap
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        target = self
        action = #selector(pressed)
        font = .systemFont(ofSize: 12, weight: .medium)
        toolTip = title
        setAccessibilityLabel(title)
        setAccessibilitySelected(selected)
      }

      required init?(coder: NSCoder) { nil }

      @objc private func pressed() { onTap?() }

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
        hovered = true
        needsDisplay = true
      }

      override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
      }

      override func draw(_ dirtyRect: NSRect) {
        let bg: NSColor
        if selectedChip {
          bg = Kind.journal.tint.withAlphaComponent(hovered ? 0.22 : 0.16)
        } else {
          bg = HaruColors.primaryTone(opacity: hovered ? 0.10 : 0.06)
        }
        bg.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()

        let textColor = selectedChip ? Kind.journal.tint : HaruColors.textPrimary
        let checkWidth: CGFloat = selectedChip ? 16 : 0
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
          .font: font ?? .systemFont(ofSize: 12, weight: .medium),
          .foregroundColor: textColor,
          .paragraphStyle: style,
        ]
        let textRect = CGRect(
          x: 8,
          y: round((bounds.height - 15) / 2),
          width: max(0, bounds.width - 16 - checkWidth),
          height: 16
        )
        (title as NSString).draw(in: textRect, withAttributes: attrs)

        if selectedChip,
          let check = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(
              .init(pointSize: 10, weight: .semibold).applying(.init(paletteColors: [Kind.journal.tint]))
            )
        {
          let sz = check.size
          check.draw(
            at: CGPoint(x: bounds.width - 8 - sz.width, y: round((bounds.height - sz.height) / 2)),
            from: .zero,
            operation: .sourceOver,
            fraction: 1
          )
        }
      }
    }

    private final class PickerActionButton: NSButton {
      var onTap: (() -> Void)?
      var fillColor: NSColor = .clear { didSet { needsDisplay = true } }
      var cornerRadius: CGFloat = 6 { didSet { needsDisplay = true } }
      private var hovered = false
      private var tracking: NSTrackingArea?

      init(
        title: String,
        symbol: String? = nil,
        tint: NSColor? = nil,
        label: String? = nil,
        onTap: @escaping () -> Void
      ) {
        self.onTap = onTap
        super.init(frame: .zero)
        isBordered = false
        target = self
        action = #selector(pressed)
        self.title = title
        font = .systemFont(ofSize: 12.5, weight: .medium)
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
          let cfg = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
          if let tint {
            image = img.withSymbolConfiguration(cfg.applying(.init(paletteColors: [tint])))
          } else {
            image = img.withSymbolConfiguration(cfg)
          }
          imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        }
        contentTintColor = tint ?? HaruColors.textPrimary
        setAccessibilityLabel(label ?? title)
        toolTip = label ?? title
      }

      required init?(coder: NSCoder) { nil }

      @objc private func pressed() {
        guard isEnabled else { return }
        onTap?()
      }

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
        hovered = true
        needsDisplay = true
      }

      override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
      }

      override func draw(_ dirtyRect: NSRect) {
        let base = fillColor
        if base != .clear || (isEnabled && (hovered || isHighlighted)) {
          let color = isHighlighted ? HaruColors.surfacePressed : (hovered && base == .clear ? HaruColors.surfaceHover : base)
          color.setFill()
          NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }
        super.draw(dirtyRect)
      }
    }
  #else
    private func makeChipButton(title: String, selected: Bool, onTap: @escaping () -> Void) -> UIButton {
      var config = UIButton.Configuration.filled()
      config.title = title
      config.baseBackgroundColor = selected
        ? Kind.journal.tint.withAlphaComponent(0.16)
        : HaruColors.primaryTone(opacity: 0.06)
      config.baseForegroundColor = selected ? Kind.journal.tint : HaruColors.textPrimary
      config.cornerStyle = .medium
      config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10)
      if selected {
        config.image = UIImage(systemName: "checkmark")?.withConfiguration(
          UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        )
        config.imagePlacement = .trailing
        config.imagePadding = 4
      }
      config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
        var out = incoming
        out.font = .preferredFont(forTextStyle: .footnote)
        return out
      }
      let button = UIButton(configuration: config, primaryAction: UIAction { _ in onTap() })
      button.accessibilityLabel = title
      button.accessibilityTraits = selected ? [.button, .selected] : [.button]
      return button
    }
  #endif

  // MARK: - Inline Entry Metadata Bar

  #if os(macOS)
    @MainActor final class EntryMetadataBar: NSView {
      private let w: Diary
      private let rowID: UUID
      private var fallbackRow: Entry
      private let surface = JournalControls.Surface(frame: .zero)
      private var popover: NSPopover?
      private var cancellables = Set<AnyCancellable>()

      private enum Field: Int { case mood, activities, place }

      init(w: Diary, row: Entry) {
        self.w = w
        self.rowID = row.id
        self.fallbackRow = row
        super.init(frame: .zero)
        addSubview(surface)
        w.objectWillChange
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.refresh() }
          .store(in: &cancellables)
        Privacy.shared.$locked
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.refresh() }
          .store(in: &cancellables)
        refresh()
      }

      required init?(coder: NSCoder) { nil }

      override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: HaruMetrics.controlHeight)
      }

      override func layout() {
        super.layout()
        surface.frame = bounds
      }

      private var currentRow: Entry { w.item(rowID) ?? fallbackRow }

      private func refresh() {
        let row = currentRow
        let moods = row.resolvedMoods
        let activities = row.activities ?? []
        let places = row.resolvedPlaces

        let moodTitle: String = {
          guard !moods.isEmpty else { return String(localized: "Mood") }
          if moods.count == 1 { return moods[0].mood }
          return "\(moods[0].mood) +\(moods.count - 1)"
        }()
        let activityTitle: String = {
          guard !activities.isEmpty else { return String(localized: "Activities") }
          if activities.count == 1 { return activities[0] }
          return "\(activities[0]) +\(activities.count - 1)"
        }()
        let placeTitle: String = {
          guard !places.isEmpty else { return String(localized: "Location") }
          if places.count == 1 { return places[0].name }
          return "\(places[0].name) +\(places.count - 1)"
        }()

        let rows = [
          trigger(String(localized: "Mood"), moodTitle, moods.isEmpty, "face.smiling",
            String(localized: "Record moods for this entry")),
          trigger(String(localized: "Activities"), activityTitle, activities.isEmpty, "figure.walk",
            String(localized: "Select activities for this entry")),
          trigger(String(localized: "Location"), placeTitle, places.isEmpty, "mappin.and.ellipse",
            String(localized: "Select or search a location")),
        ]
        let controls = JournalControls(groups: [.init(rows: rows)]) { [weak self] index, rect in
          guard let self, let field = Field(rawValue: index) else { return }
          self.present(field, from: rect)
        }
        let enabled = !row.trashed && !Privacy.shared.locked
        surface.update(
          controls,
          enabled: enabled,
          rtl: userInterfaceLayoutDirection == .rightToLeft
        )
      }

      private func trigger(
        _ label: String, _ value: String, _ empty: Bool, _ symbol: String, _ help: String
      ) -> JournalControls.Row {
        .init(
          choice: JournalControls.Choice(
            label: label,
            title: empty ? label : value,
            symbol: symbol,
            tint: empty ? HaruColors.textSecondary : Kind.journal.tint,
            placeholder: empty
          ),
          help: help
        )
      }

      private func present(_ field: Field, from rect: CGRect) {
        if let popover, popover.isShown {
          popover.close()
        }
        let row = currentRow
        let controller: NSViewController
        switch field {
        case .mood: controller = MoodPicker(w: w, row: row)
        case .activities: controller = ActivityPicker(w: w, row: row)
        case .place: controller = PlacePicker(w: w, row: row)
        }
        let panel = NSPopover()
        panel.behavior = .transient
        panel.animates = true
        panel.contentViewController = controller
        _ = controller.view
        panel.contentSize = controller.preferredContentSize
        popover = panel
        panel.show(relativeTo: rect, of: surface, preferredEdge: .maxY)
      }
    }
  #else
    @MainActor final class EntryMetadataBar: UIView {
      private let w: Diary
      private let rowID: UUID
      private var fallbackRow: Entry
      private let surface = JournalControls.Surface(frame: .zero)
      private var cancellables = Set<AnyCancellable>()

      private enum Field: Int { case mood, activities, place }

      init(w: Diary, row: Entry) {
        self.w = w
        self.rowID = row.id
        self.fallbackRow = row
        super.init(frame: .zero)
        addSubview(surface)
        w.objectWillChange
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.refresh() }
          .store(in: &cancellables)
        Privacy.shared.$locked
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.refresh() }
          .store(in: &cancellables)
        refresh()
      }

      required init?(coder: NSCoder) { nil }

      override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: HaruMetrics.controlHeight)
      }

      override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
      }

      private var currentRow: Entry { w.item(rowID) ?? fallbackRow }

      private func refresh() {
        let row = currentRow
        let moods = row.resolvedMoods
        let activities = row.activities ?? []
        let places = row.resolvedPlaces

        let moodTitle: String = {
          guard !moods.isEmpty else { return String(localized: "Mood") }
          if moods.count == 1 { return moods[0].mood }
          return "\(moods[0].mood) +\(moods.count - 1)"
        }()
        let activityTitle: String = {
          guard !activities.isEmpty else { return String(localized: "Activities") }
          if activities.count == 1 { return activities[0] }
          return "\(activities[0]) +\(activities.count - 1)"
        }()
        let placeTitle: String = {
          guard !places.isEmpty else { return String(localized: "Location") }
          if places.count == 1 { return places[0].name }
          return "\(places[0].name) +\(places.count - 1)"
        }()

        let rows = [
          trigger(String(localized: "Mood"), moodTitle, moods.isEmpty, "face.smiling",
            String(localized: "Record moods for this entry")),
          trigger(String(localized: "Activities"), activityTitle, activities.isEmpty, "figure.walk",
            String(localized: "Select activities for this entry")),
          trigger(String(localized: "Location"), placeTitle, places.isEmpty, "mappin.and.ellipse",
            String(localized: "Select or search a location")),
        ]
        let controls = JournalControls(groups: [.init(rows: rows)]) { [weak self] index, rect in
          guard let self, let field = Field(rawValue: index) else { return }
          self.present(field, from: rect)
        }
        let enabled = !row.trashed && !Privacy.shared.locked
        surface.update(
          controls,
          enabled: enabled,
          rtl: effectiveUserInterfaceLayoutDirection == .rightToLeft
        )
      }

      private func trigger(
        _ label: String, _ value: String, _ empty: Bool, _ symbol: String, _ help: String
      ) -> JournalControls.Row {
        .init(
          choice: JournalControls.Choice(
            label: label,
            title: empty ? label : value,
            symbol: symbol,
            tint: empty ? HaruColors.textSecondary : Kind.journal.tint,
            placeholder: empty
          ),
          help: help
        )
      }

      private func nearestViewController() -> UIViewController? {
        var responder: UIResponder? = next
        while let current = responder {
          if let vc = current as? UIViewController { return vc }
          responder = current.next
        }
        return window?.rootViewController
      }

      private func present(_ field: Field, from rect: CGRect) {
        guard let host = nearestViewController() else { return }
        let row = currentRow
        let controller: UIViewController
        switch field {
        case .mood: controller = MoodPicker(w: w, row: row)
        case .activities: controller = ActivityPicker(w: w, row: row)
        case .place: controller = PlacePicker(w: w, row: row)
        }
        let nav = UINavigationController(rootViewController: controller)
        if traitCollection.userInterfaceIdiom == .pad {
          nav.modalPresentationStyle = .popover
          nav.popoverPresentationController?.sourceView = surface
          nav.popoverPresentationController?.sourceRect = rect
        } else if let sheet = nav.sheetPresentationController {
          sheet.detents = [.medium(), .large()]
          sheet.prefersGrabberVisible = true
        }
        host.present(nav, animated: true)
      }
    }
  #endif

  // MARK: - MoodPicker (Multi-emotion timestamped observations)

  #if os(macOS)
    @MainActor final class MoodPicker: NSViewController, NSSearchFieldDelegate {
      static let presets = [
        "Calm", "Happy", "Grateful", "Excited",
        "Anxious", "Frustrated", "Sad", "Exhausted",
      ]

      private let w: Diary
      private let rowID: UUID
      private let fallbackRow: Entry
      private var searchText = ""
      private var cancellables = Set<AnyCancellable>()

      private let root = FlippedPanelView()
      private let titleLabel = NSTextField(labelWithString: String(localized: "Feelings"))
      private let subtitleLabel = NSTextField(labelWithString: String(localized: "· Select multiple"))
      private lazy var clearButton = PickerActionButton(title: String(localized: "Clear"), tint: Kind.journal.tint) { [weak self] in
        guard let self else { return }
        self.w.setMoods([], for: self.currentRow)
      }
      private let searchField = NSSearchField()
      private let chipsContainer = FlippedPanelView()
      private let customContainer = FlippedPanelView()
      private let divider = NSView()
      private let recordedContainer = FlippedPanelView()
      private let footerLabel = NSTextField(
        wrappingLabelWithString: String(localized: "Multiple timestamped observations can belong to one entry.")
      )

      init(w: Diary, row: Entry) {
        self.w = w
        self.rowID = row.id
        self.fallbackRow = row
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { nil }

      private var currentRow: Entry { w.item(rowID) ?? fallbackRow }
      private var current: [MoodObservation] { currentRow.resolvedMoods }

      private var candidates: [String] {
        var seen = Set<String>()
        var list: [String] = []
        for m in Self.presets + w.recentMoods {
          let key = m.lowercased()
          if seen.insert(key).inserted { list.append(m) }
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return list }
        return list.filter { $0.localizedCaseInsensitiveContains(q) }
      }

      override func loadView() {
        view = root
        root.backgroundFill = HaruColors.surfacePopover
        chipsContainer.backgroundFill = .clear
        customContainer.backgroundFill = .clear
        recordedContainer.backgroundFill = .clear

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = HaruColors.textPrimary
        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = HaruColors.textSecondary

        searchField.placeholderString = String(localized: "Search or add feeling…")
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(submitSearch)

        divider.wantsLayer = true
        divider.layer?.backgroundColor = HaruColors.divider.cgColor

        footerLabel.font = .systemFont(ofSize: 10.5)
        footerLabel.textColor = HaruColors.textSecondary

        for sub in [titleLabel, subtitleLabel, clearButton, searchField, chipsContainer, customContainer, divider, recordedContainer, footerLabel] {
          root.addSubview(sub)
        }

        w.objectWillChange
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.rebuild() }
          .store(in: &cancellables)
        rebuild()
      }

      func controlTextDidChange(_ obj: Notification) {
        searchText = searchField.stringValue
        rebuild()
      }

      @objc private func submitSearch() {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        addObservation(trimmed)
        searchText = ""
        searchField.stringValue = ""
        rebuild()
      }

      private func rebuild() {
        let width: CGFloat = 300
        let pad: CGFloat = 14
        let inner = width - pad * 2
        var y = pad

        titleLabel.sizeToFit()
        titleLabel.frame = CGRect(x: pad, y: y, width: titleLabel.frame.width, height: 18)
        subtitleLabel.sizeToFit()
        subtitleLabel.frame = CGRect(x: titleLabel.frame.maxX + 6, y: y + 2, width: subtitleLabel.frame.width, height: 15)
        clearButton.isHidden = current.isEmpty
        clearButton.frame = CGRect(x: width - pad - 48, y: y - 2, width: 48, height: 22)
        y += 28

        searchField.frame = CGRect(x: pad, y: y, width: inner, height: 26)
        y += 36

        chipsContainer.subviews.forEach { $0.removeFromSuperview() }
        let cols = 2
        let gap: CGFloat = 6
        let chipW = floor((inner - gap * CGFloat(cols - 1)) / CGFloat(cols))
        let chipH: CGFloat = 28
        for (i, feeling) in candidates.enumerated() {
          let selected = current.contains { $0.mood.caseInsensitiveCompare(feeling) == .orderedSame }
          let btn = PickerChipButton(title: feeling, selected: selected) { [weak self] in
            self?.toggle(feeling)
          }
          let col = i % cols
          let rowIdx = i / cols
          btn.frame = CGRect(x: CGFloat(col) * (chipW + gap), y: CGFloat(rowIdx) * (chipH + gap), width: chipW, height: chipH)
          chipsContainer.addSubview(btn)
        }
        let chipRows = (candidates.count + cols - 1) / cols
        let chipsH = chipRows == 0 ? 0 : CGFloat(chipRows) * chipH + CGFloat(max(0, chipRows - 1)) * gap
        chipsContainer.frame = CGRect(x: pad, y: y, width: inner, height: chipsH)
        if chipsH > 0 { y += chipsH + 10 }

        customContainer.subviews.forEach { $0.removeFromSuperview() }
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && !candidates.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
          let addBtn = PickerActionButton(
            title: String(localized: "Add \"\(trimmed)\""),
            symbol: "plus.circle.fill",
            tint: Kind.journal.tint
          ) { [weak self] in
            self?.addObservation(trimmed)
            self?.searchText = ""
            self?.searchField.stringValue = ""
            self?.rebuild()
          }
          addBtn.alignment = .left
          addBtn.frame = CGRect(x: 0, y: 0, width: inner, height: 24)
          customContainer.addSubview(addBtn)
          customContainer.frame = CGRect(x: pad, y: y, width: inner, height: 24)
          y += 32
        } else {
          customContainer.frame = .zero
        }

        recordedContainer.subviews.forEach { $0.removeFromSuperview() }
        if !current.isEmpty {
          divider.isHidden = false
          divider.frame = CGRect(x: pad, y: y, width: inner, height: 1)
          y += 10

          var ry: CGFloat = 0
          let heading = NSTextField(labelWithString: String(localized: "Recorded observations"))
          heading.font = .systemFont(ofSize: 11, weight: .semibold)
          heading.textColor = HaruColors.textSecondary
          heading.frame = CGRect(x: 0, y: ry, width: inner, height: 15)
          recordedContainer.addSubview(heading)
          ry += 20

          for obs in current {
            let nameLabel = NSTextField(labelWithString: obs.mood)
            nameLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
            nameLabel.textColor = HaruColors.textPrimary
            nameLabel.frame = CGRect(x: 0, y: ry + 2, width: inner - 84, height: 18)

            let timeLabel = NSTextField(labelWithString: obs.recordedAt.formatted(date: .omitted, time: .shortened))
            timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            timeLabel.textColor = HaruColors.textSecondary
            timeLabel.alignment = .right
            timeLabel.frame = CGRect(x: inner - 82, y: ry + 3, width: 58, height: 16)

            let removeBtn = PickerActionButton(
              title: "",
              symbol: "xmark.circle.fill",
              tint: HaruColors.textSecondary,
              label: String(localized: "Remove \(obs.mood)")
            ) { [weak self] in
              self?.remove(obs)
            }
            removeBtn.frame = CGRect(x: inner - 20, y: ry, width: 20, height: 20)

            recordedContainer.addSubview(nameLabel)
            recordedContainer.addSubview(timeLabel)
            recordedContainer.addSubview(removeBtn)
            ry += 24
          }
          recordedContainer.frame = CGRect(x: pad, y: y, width: inner, height: ry)
          y += ry + 8
        } else {
          divider.isHidden = true
          recordedContainer.frame = .zero
        }

        footerLabel.frame = CGRect(x: pad, y: y, width: inner, height: 28)
        y += 28 + pad

        let size = CGSize(width: width, height: y)
        root.frame.size = size
        preferredContentSize = size
      }

      private func toggle(_ feeling: String) {
        var list = current
        if let idx = list.firstIndex(where: { $0.mood.caseInsensitiveCompare(feeling) == .orderedSame }) {
          list.remove(at: idx)
        } else {
          list.append(MoodObservation(mood: feeling, recordedAt: Date()))
        }
        w.setMoods(list, for: currentRow)
      }

      private func addObservation(_ feeling: String) {
        var list = current
        list.append(MoodObservation(mood: feeling, recordedAt: Date()))
        w.setMoods(list, for: currentRow)
      }

      private func remove(_ obs: MoodObservation) {
        let list = current.filter { $0.id != obs.id }
        w.setMoods(list, for: currentRow)
      }
    }
  #else
    @MainActor final class MoodPicker: UIViewController, UITextFieldDelegate {
      static let presets = [
        "Calm", "Happy", "Grateful", "Excited",
        "Anxious", "Frustrated", "Sad", "Exhausted",
      ]

      private let w: Diary
      private let rowID: UUID
      private let fallbackRow: Entry
      private var searchText = ""
      private var cancellables = Set<AnyCancellable>()

      private let scroll = UIScrollView()
      private let stack = UIStackView()
      private let searchField = UISearchTextField()
      private let chipsStack = UIStackView()
      private let customStack = UIStackView()
      private let recordedStack = UIStackView()

      init(w: Diary, row: Entry) {
        self.w = w
        self.rowID = row.id
        self.fallbackRow = row
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "Feelings")
      }

      required init?(coder: NSCoder) { nil }

      private var currentRow: Entry { w.item(rowID) ?? fallbackRow }
      private var current: [MoodObservation] { currentRow.resolvedMoods }

      private var candidates: [String] {
        var seen = Set<String>()
        var list: [String] = []
        for m in Self.presets + w.recentMoods {
          let key = m.lowercased()
          if seen.insert(key).inserted { list.append(m) }
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return list }
        return list.filter { $0.localizedCaseInsensitiveContains(q) }
      }

      override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HaruColors.surfaceBase
        navigationItem.rightBarButtonItem = UIBarButtonItem(
          barButtonSystemItem: .done,
          target: self,
          action: #selector(closeSelf)
        )

        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
          scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
          scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
          scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
          scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
          stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
          stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 16),
          stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -16),
          stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
        ])

        searchField.placeholder = String(localized: "Search or add feeling…")
        searchField.returnKeyType = .done
        searchField.delegate = self
        searchField.addTarget(self, action: #selector(searchChanged), for: .editingChanged)
        stack.addArrangedSubview(searchField)

        chipsStack.axis = .vertical
        chipsStack.spacing = 8
        stack.addArrangedSubview(chipsStack)

        customStack.axis = .vertical
        customStack.spacing = 6
        stack.addArrangedSubview(customStack)

        recordedStack.axis = .vertical
        recordedStack.spacing = 8
        stack.addArrangedSubview(recordedStack)

        let footer = UILabel()
        footer.text = String(localized: "Multiple timestamped observations can belong to one entry.")
        footer.font = .preferredFont(forTextStyle: .caption2)
        footer.textColor = HaruColors.textSecondary
        footer.numberOfLines = 0
        stack.addArrangedSubview(footer)

        w.objectWillChange
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.rebuild() }
          .store(in: &cancellables)
        rebuild()
      }

      @objc private func closeSelf() { dismiss(animated: true) }

      @objc private func searchChanged() {
        searchText = searchField.text ?? ""
        rebuild()
      }

      func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
          addObservation(trimmed)
          searchText = ""
          searchField.text = ""
          rebuild()
        }
        textField.resignFirstResponder()
        return true
      }

      private func rebuild() {
        navigationItem.leftBarButtonItem = current.isEmpty ? nil : UIBarButtonItem(
          title: String(localized: "Clear"),
          style: .plain,
          target: self,
          action: #selector(clearAll)
        )
        navigationItem.leftBarButtonItem?.tintColor = Kind.journal.tint

        chipsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let items = candidates
        var idx = 0
        while idx < items.count {
          let row = UIStackView()
          row.axis = .horizontal
          row.spacing = 8
          row.distribution = .fillEqually
          for col in 0..<2 {
            let pos = idx + col
            if pos < items.count {
              let feeling = items[pos]
              let selected = current.contains { $0.mood.caseInsensitiveCompare(feeling) == .orderedSame }
              row.addArrangedSubview(makeChipButton(title: feeling, selected: selected) { [weak self] in
                self?.toggle(feeling)
              })
            } else {
              row.addArrangedSubview(UIView())
            }
          }
          chipsStack.addArrangedSubview(row)
          idx += 2
        }

        customStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && !items.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
          var cfg = UIButton.Configuration.plain()
          cfg.title = String(localized: "Add \"\(trimmed)\"")
          cfg.image = UIImage(systemName: "plus.circle.fill")
          cfg.imagePadding = 6
          cfg.baseForegroundColor = Kind.journal.tint
          let addBtn = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in
            self?.addObservation(trimmed)
            self?.searchText = ""
            self?.searchField.text = ""
            self?.rebuild()
          })
          addBtn.contentHorizontalAlignment = .leading
          customStack.addArrangedSubview(addBtn)
        }

        recordedStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if !current.isEmpty {
          let heading = UILabel()
          heading.text = String(localized: "Recorded observations")
          heading.font = .preferredFont(forTextStyle: .caption1)
          heading.textColor = HaruColors.textSecondary
          recordedStack.addArrangedSubview(heading)

          for obs in current {
            let row = UIStackView()
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 8

            let name = UILabel()
            name.text = obs.mood
            name.font = .preferredFont(forTextStyle: .callout)
            name.textColor = HaruColors.textPrimary

            let time = UILabel()
            time.text = obs.recordedAt.formatted(date: .omitted, time: .shortened)
            time.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            time.textColor = HaruColors.textSecondary
            time.setContentHuggingPriority(.required, for: .horizontal)

            let removeBtn = UIButton(type: .system, primaryAction: UIAction { [weak self] _ in
              self?.remove(obs)
            })
            removeBtn.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
            removeBtn.tintColor = HaruColors.textSecondary
            removeBtn.accessibilityLabel = String(localized: "Remove \(obs.mood)")
            removeBtn.setContentHuggingPriority(.required, for: .horizontal)

            row.addArrangedSubview(name)
            row.addArrangedSubview(time)
            row.addArrangedSubview(removeBtn)
            recordedStack.addArrangedSubview(row)
          }
        }
      }

      @objc private func clearAll() {
        w.setMoods([], for: currentRow)
      }

      private func toggle(_ feeling: String) {
        var list = current
        if let idx = list.firstIndex(where: { $0.mood.caseInsensitiveCompare(feeling) == .orderedSame }) {
          list.remove(at: idx)
        } else {
          list.append(MoodObservation(mood: feeling, recordedAt: Date()))
        }
        w.setMoods(list, for: currentRow)
      }

      private func addObservation(_ feeling: String) {
        var list = current
        list.append(MoodObservation(mood: feeling, recordedAt: Date()))
        w.setMoods(list, for: currentRow)
      }

      private func remove(_ obs: MoodObservation) {
        let list = current.filter { $0.id != obs.id }
        w.setMoods(list, for: currentRow)
      }
    }
  #endif

  // MARK: - ActivityPicker (Reusable multi-select activities)

  #if os(macOS)
    @MainActor final class ActivityPicker: NSViewController, NSSearchFieldDelegate {
      static let presets = [
        "Walking", "Reading", "Coffee", "Cooking",
        "Workout", "Family", "Friends", "Writing",
        "Travel", "Music", "Rest", "Work",
      ]

      private let w: Diary
      private let rowID: UUID
      private let fallbackRow: Entry
      private var searchText = ""
      private var cancellables = Set<AnyCancellable>()

      private let root = FlippedPanelView()
      private let titleLabel = NSTextField(labelWithString: String(localized: "Activities"))
      private lazy var clearButton = PickerActionButton(title: String(localized: "Clear"), tint: Kind.journal.tint) { [weak self] in
        guard let self else { return }
        self.w.setActivities([], for: self.currentRow)
      }
      private let searchField = NSSearchField()
      private let scrollView = NSScrollView()
      private let chipsDoc = FlippedPanelView()
      private let customContainer = FlippedPanelView()

      init(w: Diary, row: Entry) {
        self.w = w
        self.rowID = row.id
        self.fallbackRow = row
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { nil }

      private var currentRow: Entry { w.item(rowID) ?? fallbackRow }
      private var current: [String] { currentRow.activities ?? [] }

      private var suggestions: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for act in w.knownActivities + Self.presets {
          let key = act.lowercased()
          if seen.insert(key).inserted { result.append(act) }
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return result }
        return result.filter { $0.localizedCaseInsensitiveContains(q) }
      }

      override func loadView() {
        view = root
        root.backgroundFill = HaruColors.surfacePopover
        chipsDoc.backgroundFill = .clear
        customContainer.backgroundFill = .clear

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = HaruColors.textPrimary

        searchField.placeholderString = String(localized: "Search or add activity…")
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(submitSearch)

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = chipsDoc

        for sub in [titleLabel, clearButton, searchField, scrollView, customContainer] {
          root.addSubview(sub)
        }

        w.objectWillChange
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.rebuild() }
          .store(in: &cancellables)
        rebuild()
      }

      func controlTextDidChange(_ obj: Notification) {
        searchText = searchField.stringValue
        rebuild()
      }

      @objc private func submitSearch() {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        add(trimmed)
        searchText = ""
        searchField.stringValue = ""
        rebuild()
      }

      private func rebuild() {
        let width: CGFloat = 300
        let pad: CGFloat = 14
        let inner = width - pad * 2
        var y = pad

        titleLabel.sizeToFit()
        titleLabel.frame = CGRect(x: pad, y: y, width: titleLabel.frame.width, height: 18)
        clearButton.isHidden = current.isEmpty
        clearButton.frame = CGRect(x: width - pad - 48, y: y - 2, width: 48, height: 22)
        y += 28

        searchField.frame = CGRect(x: pad, y: y, width: inner, height: 26)
        y += 36

        chipsDoc.subviews.forEach { $0.removeFromSuperview() }
        let items = suggestions
        let cols = 2
        let gap: CGFloat = 6
        let chipW = floor((inner - gap * CGFloat(cols - 1)) / CGFloat(cols))
        let chipH: CGFloat = 28
        for (i, activity) in items.enumerated() {
          let selected = current.contains { $0.caseInsensitiveCompare(activity) == .orderedSame }
          let btn = PickerChipButton(title: activity, selected: selected) { [weak self] in
            self?.toggle(activity)
          }
          let col = i % cols
          let rowIdx = i / cols
          btn.frame = CGRect(x: CGFloat(col) * (chipW + gap), y: CGFloat(rowIdx) * (chipH + gap), width: chipW, height: chipH)
          chipsDoc.addSubview(btn)
        }
        let rows = (items.count + cols - 1) / cols
        let contentH = rows == 0 ? 0 : CGFloat(rows) * chipH + CGFloat(max(0, rows - 1)) * gap
        chipsDoc.frame = CGRect(x: 0, y: 0, width: inner, height: contentH)
        let visibleH = min(220, contentH)
        scrollView.frame = CGRect(x: pad, y: y, width: inner, height: visibleH)
        if visibleH > 0 { y += visibleH + 10 }

        customContainer.subviews.forEach { $0.removeFromSuperview() }
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && !items.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
          let addBtn = PickerActionButton(
            title: String(localized: "Add \"\(trimmed)\""),
            symbol: "plus.circle.fill",
            tint: Kind.journal.tint
          ) { [weak self] in
            self?.add(trimmed)
            self?.searchText = ""
            self?.searchField.stringValue = ""
            self?.rebuild()
          }
          addBtn.alignment = .left
          addBtn.frame = CGRect(x: 0, y: 0, width: inner, height: 24)
          customContainer.addSubview(addBtn)
          customContainer.frame = CGRect(x: pad, y: y, width: inner, height: 24)
          y += 32
        } else {
          customContainer.frame = .zero
        }

        let size = CGSize(width: width, height: y + pad)
        root.frame.size = size
        preferredContentSize = size
      }

      private func toggle(_ activity: String) {
        var list = current
        if let idx = list.firstIndex(where: { $0.caseInsensitiveCompare(activity) == .orderedSame }) {
          list.remove(at: idx)
        } else {
          list.append(activity)
        }
        w.setActivities(list, for: currentRow)
      }

      private func add(_ activity: String) {
        var list = current
        if !list.contains(where: { $0.caseInsensitiveCompare(activity) == .orderedSame }) {
          list.append(activity)
          w.setActivities(list, for: currentRow)
        }
      }
    }
  #else
    @MainActor final class ActivityPicker: UIViewController, UITextFieldDelegate {
      static let presets = [
        "Walking", "Reading", "Coffee", "Cooking",
        "Workout", "Family", "Friends", "Writing",
        "Travel", "Music", "Rest", "Work",
      ]

      private let w: Diary
      private let rowID: UUID
      private let fallbackRow: Entry
      private var searchText = ""
      private var cancellables = Set<AnyCancellable>()

      private let scroll = UIScrollView()
      private let stack = UIStackView()
      private let searchField = UISearchTextField()
      private let chipsStack = UIStackView()
      private let customStack = UIStackView()

      init(w: Diary, row: Entry) {
        self.w = w
        self.rowID = row.id
        self.fallbackRow = row
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "Activities")
      }

      required init?(coder: NSCoder) { nil }

      private var currentRow: Entry { w.item(rowID) ?? fallbackRow }
      private var current: [String] { currentRow.activities ?? [] }

      private var suggestions: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for act in w.knownActivities + Self.presets {
          let key = act.lowercased()
          if seen.insert(key).inserted { result.append(act) }
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return result }
        return result.filter { $0.localizedCaseInsensitiveContains(q) }
      }

      override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HaruColors.surfaceBase
        navigationItem.rightBarButtonItem = UIBarButtonItem(
          barButtonSystemItem: .done,
          target: self,
          action: #selector(closeSelf)
        )

        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
          scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
          scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
          scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
          scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
          stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
          stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 16),
          stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -16),
          stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
        ])

        searchField.placeholder = String(localized: "Search or add activity…")
        searchField.returnKeyType = .done
        searchField.delegate = self
        searchField.addTarget(self, action: #selector(searchChanged), for: .editingChanged)
        stack.addArrangedSubview(searchField)

        chipsStack.axis = .vertical
        chipsStack.spacing = 8
        stack.addArrangedSubview(chipsStack)

        customStack.axis = .vertical
        customStack.spacing = 6
        stack.addArrangedSubview(customStack)

        w.objectWillChange
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.rebuild() }
          .store(in: &cancellables)
        rebuild()
      }

      @objc private func closeSelf() { dismiss(animated: true) }

      @objc private func searchChanged() {
        searchText = searchField.text ?? ""
        rebuild()
      }

      func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
          add(trimmed)
          searchText = ""
          searchField.text = ""
          rebuild()
        }
        textField.resignFirstResponder()
        return true
      }

      private func rebuild() {
        navigationItem.leftBarButtonItem = current.isEmpty ? nil : UIBarButtonItem(
          title: String(localized: "Clear"),
          style: .plain,
          target: self,
          action: #selector(clearAll)
        )
        navigationItem.leftBarButtonItem?.tintColor = Kind.journal.tint

        chipsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let items = suggestions
        var idx = 0
        while idx < items.count {
          let row = UIStackView()
          row.axis = .horizontal
          row.spacing = 8
          row.distribution = .fillEqually
          for col in 0..<2 {
            let pos = idx + col
            if pos < items.count {
              let activity = items[pos]
              let selected = current.contains { $0.caseInsensitiveCompare(activity) == .orderedSame }
              row.addArrangedSubview(makeChipButton(title: activity, selected: selected) { [weak self] in
                self?.toggle(activity)
              })
            } else {
              row.addArrangedSubview(UIView())
            }
          }
          chipsStack.addArrangedSubview(row)
          idx += 2
        }

        customStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && !items.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
          var cfg = UIButton.Configuration.plain()
          cfg.title = String(localized: "Add \"\(trimmed)\"")
          cfg.image = UIImage(systemName: "plus.circle.fill")
          cfg.imagePadding = 6
          cfg.baseForegroundColor = Kind.journal.tint
          let addBtn = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in
            self?.add(trimmed)
            self?.searchText = ""
            self?.searchField.text = ""
            self?.rebuild()
          })
          addBtn.contentHorizontalAlignment = .leading
          customStack.addArrangedSubview(addBtn)
        }
      }

      @objc private func clearAll() {
        w.setActivities([], for: currentRow)
      }

      private func toggle(_ activity: String) {
        var list = current
        if let idx = list.firstIndex(where: { $0.caseInsensitiveCompare(activity) == .orderedSame }) {
          list.remove(at: idx)
        } else {
          list.append(activity)
        }
        w.setActivities(list, for: currentRow)
      }

      private func add(_ activity: String) {
        var list = current
        if !list.contains(where: { $0.caseInsensitiveCompare(activity) == .orderedSame }) {
          list.append(activity)
          w.setActivities(list, for: currentRow)
        }
      }
    }
  #endif

  // MARK: - Place Autocomplete Helper (MKLocalSearchCompleter)

  @MainActor
  private final class PlaceSearchModel: NSObject, MKLocalSearchCompleterDelegate {
    var onChange: (() -> Void)?
    var query = "" {
      didSet {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        completions = []
        if trimmed.isEmpty {
          completer.cancel()
        } else {
          completer.queryFragment = trimmed
        }
        onChange?()
      }
    }
    var completions: [MKLocalSearchCompletion] = [] {
      didSet { onChange?() }
    }
    var resolving = false {
      didSet { onChange?() }
    }
    private let completer = MKLocalSearchCompleter()

    override init() {
      super.init()
      completer.delegate = self
      completer.resultTypes = [.pointOfInterest, .address]
    }

    func cancel() {
      completer.cancel()
      if !query.isEmpty {
        query = ""
      } else if !completions.isEmpty {
        completions = []
      }
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
      let fragment = completer.queryFragment
      let results = Array(completer.results.prefix(6))
      Task { @MainActor in
        guard !fragment.isEmpty, self.query.trimmingCharacters(in: .whitespacesAndNewlines) == fragment else { return }
        self.completions = results
      }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
      let fragment = completer.queryFragment
      Task { @MainActor in
        guard self.query.trimmingCharacters(in: .whitespacesAndNewlines) == fragment else { return }
        self.completions = []
      }
    }

    func resolve(_ completion: MKLocalSearchCompletion) async -> PlaceEntry {
      resolving = true
      defer { resolving = false }
      let request = MKLocalSearch.Request(completion: completion)
      let search = MKLocalSearch(request: request)
      if let response = try? await search.start(), let item = response.mapItems.first {
        let coord: CLLocationCoordinate2D
        let resolvedAddress: String?
        if #available(macOS 26.0, iOS 26.0, *) {
          coord = item.location.coordinate
          resolvedAddress = completion.subtitle.isEmpty ? item.address?.shortAddress : completion.subtitle
        } else {
          coord = item.placemark.coordinate
          resolvedAddress = completion.subtitle.isEmpty ? item.placemark.title : completion.subtitle
        }
        let name = item.name ?? completion.title
        return PlaceEntry(
          name: name,
          address: resolvedAddress,
          latitude: coord.latitude,
          longitude: coord.longitude,
          recordedAt: Date()
        )
      }
      return PlaceEntry(
        name: completion.title,
        address: completion.subtitle.isEmpty ? nil : completion.subtitle,
        recordedAt: Date()
      )
    }
  }

  // MARK: - Current Location Resolver (One-Shot CoreLocation + Reverse Geocoding)

  enum JournalLocationAccess {
    case ask, locate, settings, unavailable

    init(_ status: CLAuthorizationStatus) {
      switch status {
      case .notDetermined: self = .ask
      case .restricted, .denied: self = .settings
      case .authorizedAlways: self = .locate
      #if !os(macOS)
        case .authorizedWhenInUse: self = .locate
      #endif
      default: self = .unavailable
      }
    }
  }

  @MainActor
  private final class CurrentLocationModel: NSObject, CLLocationManagerDelegate {
    var onChange: (() -> Void)?
    var locating = false { didSet { onChange?() } }
    var errorMessage: String? { didSet { onChange?() } }
    var needsSettings = false { didSet { onChange?() } }
    var isAuthorized = false { didSet { onChange?() } }

    private let manager = CLLocationManager()
    private var pendingRequest = false
    private var requestID = UUID()
    private var onResolved: ((PlaceEntry) -> Void)?

    override init() {
      super.init()
      manager.delegate = self
      manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
      isAuthorized = JournalLocationAccess(manager.authorizationStatus) == .locate
    }

    func cancel() {
      requestID = UUID()
      pendingRequest = false
      onResolved = nil
      locating = false
      manager.stopUpdatingLocation()
    }

    func requestCurrentLocation(onResolved: @escaping (PlaceEntry) -> Void) {
      requestID = UUID()
      self.onResolved = onResolved
      errorMessage = nil
      needsSettings = false

      locating = true
      applyAccess(JournalLocationAccess(manager.authorizationStatus), userInitiated: true)
    }

    private func applyAccess(_ access: JournalLocationAccess, userInitiated: Bool) {
      isAuthorized = access == .locate
      guard locating else { return }
      switch access {
      case .ask:
        guard userInitiated else { return }
        pendingRequest = true
        manager.requestWhenInUseAuthorization()
      case .locate:
        guard userInitiated || pendingRequest else { return }
        pendingRequest = false
        manager.requestLocation()
      case .settings, .unavailable:
        cancel()
        needsSettings = true
        #if os(macOS)
          let denied = "Location access is off. Allow it in System Settings to use your current location."
        #else
          let denied = "Location access is off. Allow it in Settings to use your current location."
        #endif
        errorMessage = access == .settings ? denied : "Location access is unavailable."
      }
    }

    func openLocationSettings() {
      #if os(macOS)
        if let url = URL(
          string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices"
        ) {
          NSWorkspace.shared.open(url)
        }
      #else
        if let url = URL(string: UIApplication.openSettingsURLString) {
          UIApplication.shared.open(url)
        }
      #endif
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
      Task { @MainActor in
        self.applyAccess(JournalLocationAccess(self.manager.authorizationStatus), userInitiated: false)
      }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
      guard let location = locations.last else { return }
      Task { @MainActor in
        guard self.locating, self.isAuthorized else { return }
        let request = self.requestID
        let place = await Self.reverseGeocode(location)
        guard self.locating, self.requestID == request, self.isAuthorized else { return }
        self.locating = false
        self.errorMessage = nil
        self.needsSettings = false
        self.onResolved?(place)
        self.onResolved = nil
      }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
      let clCode = (error as? CLError)?.code
      Task { @MainActor in
        guard self.locating || self.pendingRequest else { return }
        self.cancel()
        if clCode == .denied {
          self.needsSettings = true
          #if os(macOS)
            self.errorMessage = "Location access is off. Allow it in System Settings."
          #else
            self.errorMessage = "Location access is off. Allow it in Settings."
          #endif
        } else {
          self.errorMessage = "Couldn't get your current location. Try again or pick on the map."
        }
      }
    }

    private static func reverseGeocode(_ location: CLLocation) async -> PlaceEntry {
      let coord = location.coordinate
      if #available(macOS 26.0, iOS 26.0, *) {
        if let request = MKReverseGeocodingRequest(location: location),
          let mapItems = try? await request.mapItems,
          let item = mapItems.first
        {
          let rawName = item.name?.trimmingCharacters(in: .whitespacesAndNewlines)
          let shortAddress = item.address?.shortAddress?.trimmingCharacters(in: .whitespacesAndNewlines)
          let fullAddress = item.address?.fullAddress.trimmingCharacters(in: .whitespacesAndNewlines)
          let name =
            (rawName?.isEmpty == false ? rawName : nil)
            ?? (shortAddress?.isEmpty == false ? shortAddress : nil)
            ?? "Current Location"
          let addressCandidate =
            (shortAddress?.isEmpty == false && shortAddress != name) ? shortAddress : fullAddress
          let address = (addressCandidate?.isEmpty == false && addressCandidate != name) ? addressCandidate : nil
          return PlaceEntry(
            name: name,
            address: address,
            latitude: coord.latitude,
            longitude: coord.longitude,
            recordedAt: Date()
          )
        }
      } else {
        let geocoder = CLGeocoder()
        if let placemark = try? await geocoder.reverseGeocodeLocation(location).first {
          let name =
            placemark.name
            ?? placemark.locality
            ?? placemark.subAdministrativeArea
            ?? "Current Location"
          let parts = [
            placemark.thoroughfare,
            placemark.subLocality,
            placemark.locality,
            placemark.administrativeArea,
          ].compactMap { $0 }.filter { !$0.isEmpty }
          let joined = parts.isEmpty ? nil : parts.joined(separator: ", ")
          return PlaceEntry(
            name: name,
            address: joined == name ? nil : joined,
            latitude: coord.latitude,
            longitude: coord.longitude,
            recordedAt: Date()
          )
        }
      }
      return PlaceEntry(
        name: "Current Location",
        address: String(format: "%.5f, %.5f", coord.latitude, coord.longitude),
        latitude: coord.latitude,
        longitude: coord.longitude,
        recordedAt: Date()
      )
    }
  }

  // MARK: - PlacePicker (Autocomplete, Current Location, Saved Places, Map Selection, Korea External Maps)

  #if os(macOS)
    @MainActor final class PlacePicker: NSViewController, NSSearchFieldDelegate {
      private let w: Diary
      private let rowID: UUID
      private let fallbackRow: Entry
      private let searcher = PlaceSearchModel()
      private let locator = CurrentLocationModel()
      private var showingMap = false
      private var customPin: CLLocationCoordinate2D?
      private var linkText = ""
      private var showingLinkInput = false
      private var linkError: String?
      private var resolution: Task<Void, Never>?
      private var cancellables = Set<AnyCancellable>()

      private let root = FlippedPanelView()
      private let titleLabel = NSTextField(labelWithString: String(localized: "Location"))
      private lazy var clearButton = PickerActionButton(title: String(localized: "Clear"), tint: Kind.journal.tint) { [weak self] in
        guard let self else { return }
        self.customPin = nil
        self.w.setPlaces([], for: self.currentRow)
      }
      private let searchField = NSSearchField()
      private let spinner = NSProgressIndicator()
      private lazy var locateButton = PickerActionButton(
        title: String(localized: "Use Current Location"),
        symbol: "location.fill",
        tint: Kind.journal.tint
      ) { [weak self] in
        self?.requestLocation()
      }
      private let locatorErrorLabel = NSTextField(wrappingLabelWithString: "")
      private lazy var settingsButton = PickerActionButton(
        title: String(localized: "Open Settings"),
        tint: Kind.journal.tint
      ) { [weak self] in
        self?.locator.openLocationSettings()
      }
      private let groupsSurface = JournalControls.Surface(frame: .zero)
      private let divider = NSView()
      private lazy var mapToggleButton = PickerActionButton(
        title: String(localized: "Pick on map"),
        symbol: "map"
      ) { [weak self] in
        guard let self else { return }
        self.showingMap.toggle()
        self.rebuild()
      }
      private lazy var pasteLinkButton = PickerActionButton(
        title: String(localized: "Paste map link"),
        symbol: "link",
        label: String(localized: "Paste map link")
      ) { [weak self] in
        guard let self else { return }
        self.showingLinkInput.toggle()
        self.rebuild()
      }
      private let linkField = NSTextField()
      private lazy var addLinkButton = PickerActionButton(
        title: String(localized: "Add"),
        tint: Kind.journal.tint,
        label: String(localized: "Add")
      ) { [weak self] in
        self?.submitLink()
      }
      private let linkErrorLabel = NSTextField(wrappingLabelWithString: "")
      private lazy var pinMap: JournalPinMap = {
        let map = JournalPinMap(pin: nil, authorized: false) { [weak self] point in
          guard let self else { return }
          self.customPin = point
          let name = self.query.isEmpty ? "Pinned Location" : self.query
          self.addPlace(
            PlaceEntry(name: name, latitude: point.latitude, longitude: point.longitude, recordedAt: Date())
          )
        }
        map.wantsLayer = true
        map.layer?.cornerRadius = 8
        map.layer?.masksToBounds = true
        return map
      }()

      init(w: Diary, row: Entry) {
        self.w = w
        self.rowID = row.id
        self.fallbackRow = row
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { nil }

      private var currentRow: Entry { w.item(rowID) ?? fallbackRow }
      private var current: [PlaceEntry] { w.item(rowID)?.resolvedPlaces ?? [] }
      private var query: String { searcher.query.trimmingCharacters(in: .whitespacesAndNewlines) }
      private var isEditable: Bool { w.item(rowID)?.trashed == false && !Privacy.shared.locked }

      override func loadView() {
        view = root
        root.backgroundFill = HaruColors.surfacePopover

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = HaruColors.textPrimary

        searchField.placeholderString = String(localized: "Search place or address…")
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(submitQueryAction)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        locateButton.fillColor = Kind.journal.tint.withAlphaComponent(0.1)
        locateButton.cornerRadius = 8
        locateButton.alignment = .left

        locatorErrorLabel.font = .systemFont(ofSize: 11)
        locatorErrorLabel.textColor = HaruColors.textSecondary

        divider.wantsLayer = true
        divider.layer?.backgroundColor = HaruColors.divider.cgColor

        linkField.placeholderString = "Naver, Kakao, Google, or Apple Maps URL…"
        linkField.setAccessibilityLabel(String(localized: "Map URL"))
        linkField.delegate = self
        linkField.target = self
        linkField.action = #selector(submitLinkAction)

        linkErrorLabel.font = .systemFont(ofSize: 11)
        linkErrorLabel.textColor = HaruColors.validationError

        for sub in [
          titleLabel, clearButton, searchField, spinner, locateButton,
          locatorErrorLabel, settingsButton, groupsSurface, divider,
          mapToggleButton, pasteLinkButton, linkField, addLinkButton,
          linkErrorLabel, pinMap,
        ] {
          root.addSubview(sub)
        }

        searcher.onChange = { [weak self] in self?.rebuild() }
        locator.onChange = { [weak self] in self?.rebuild() }

        w.objectWillChange
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.rebuild() }
          .store(in: &cancellables)
        Privacy.shared.$locked
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.rebuild() }
          .store(in: &cancellables)
        rebuild()
      }

      override func viewWillDisappear() {
        super.viewWillDisappear()
        resolution?.cancel()
        resolution = nil
        locator.cancel()
        searcher.cancel()
      }

      func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSTextField {
          if field === searchField {
            resolution?.cancel()
            searcher.query = searchField.stringValue
          } else if field === linkField {
            linkText = linkField.stringValue
            linkError = nil
            rebuild()
          }
        }
      }

      @objc private func submitQueryAction() { submitQuery() }
      @objc private func submitLinkAction() { submitLink() }

      private func submitQuery() {
        guard !query.isEmpty else { return }
        addPlace(MapProviderAdapter.parseSharedLink(query) ?? PlaceEntry(name: query, recordedAt: Date()))
        searcher.query = ""
        searchField.stringValue = ""
      }

      private func submitLink() {
        guard let place = MapProviderAdapter.parseSharedLink(linkText) else {
          linkError = "Paste a valid Naver Map, KakaoMap, Google Maps, or Apple Maps link."
          rebuild()
          return
        }
        addPlace(place)
        linkText = ""
        linkField.stringValue = ""
        linkError = nil
        showingLinkInput = false
        rebuild()
      }

      private func requestLocation() {
        locator.requestCurrentLocation { [weak self] place in
          guard let self else { return }
          if let lat = place.latitude, let lon = place.longitude, place.hasCoordinate {
            self.customPin = CLLocationCoordinate2D(latitude: lat, longitude: lon)
          }
          self.addPlace(place)
        }
      }

      private func rebuild() {
        let width: CGFloat = 330
        let pad: CGFloat = 14
        let inner = width - pad * 2
        let enabled = isEditable
        var y = pad

        titleLabel.sizeToFit()
        titleLabel.frame = CGRect(x: pad, y: y, width: titleLabel.frame.width, height: 18)
        clearButton.isHidden = current.isEmpty
        clearButton.isEnabled = enabled
        clearButton.frame = CGRect(x: width - pad - 48, y: y - 2, width: 48, height: 22)
        y += 26

        let spinnerW: CGFloat = searcher.resolving ? 20 : 0
        searchField.isEnabled = enabled
        searchField.frame = CGRect(x: pad, y: y, width: inner - (spinnerW > 0 ? spinnerW + 6 : 0), height: 26)
        if searcher.resolving {
          spinner.frame = CGRect(x: width - pad - 16, y: y + 5, width: 16, height: 16)
          spinner.startAnimation(nil)
        } else {
          spinner.stopAnimation(nil)
        }
        y += 34

        let locateTitle = locator.locating
          ? String(localized: "Getting current location…")
          : String(localized: "Use Current Location")
        locateButton.title = locateTitle
        locateButton.setAccessibilityLabel(locateTitle)
        locateButton.isEnabled = enabled && !locator.locating
        locateButton.frame = CGRect(x: pad, y: y, width: inner, height: 28)
        y += 36

        if let message = locator.errorMessage {
          locatorErrorLabel.isHidden = false
          locatorErrorLabel.stringValue = message
          locatorErrorLabel.frame = CGRect(x: pad, y: y, width: inner, height: 30)
          y += 34
          settingsButton.isHidden = !locator.needsSettings
          if locator.needsSettings {
            settingsButton.frame = CGRect(x: pad, y: y, width: 110, height: 22)
            y += 28
          }
        } else {
          locatorErrorLabel.isHidden = true
          settingsButton.isHidden = true
        }

        let groups = placeGroups
        if !groups.isEmpty {
          groupsSurface.isHidden = false
          groupsSurface.update(
            JournalControls(groups: groups),
            enabled: enabled,
            rtl: root.userInterfaceLayoutDirection == .rightToLeft
          )
          let h = min(200, groupsSurface.preferredHeight)
          groupsSurface.frame = CGRect(x: pad, y: y, width: inner, height: h)
          y += h + 10
        } else {
          groupsSurface.isHidden = true
          groupsSurface.frame = .zero
        }

        divider.frame = CGRect(x: pad, y: y, width: inner, height: 1)
        y += 10

        let mapTitle = showingMap ? String(localized: "Hide map") : String(localized: "Pick on map")
        mapToggleButton.title = mapTitle
        mapToggleButton.setAccessibilityLabel(mapTitle)
        mapToggleButton.isEnabled = enabled
        mapToggleButton.frame = CGRect(x: pad, y: y, width: 120, height: 24)
        pasteLinkButton.isEnabled = enabled
        pasteLinkButton.frame = CGRect(x: pad + 128, y: y, width: 130, height: 24)
        y += 32

        linkField.isHidden = !showingLinkInput
        addLinkButton.isHidden = !showingLinkInput
        if showingLinkInput {
          linkField.isEnabled = enabled
          linkField.frame = CGRect(x: pad, y: y, width: inner - 54, height: 24)
          addLinkButton.isEnabled = enabled && !linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          addLinkButton.frame = CGRect(x: width - pad - 48, y: y, width: 48, height: 24)
          y += 30
          if let linkError {
            linkErrorLabel.isHidden = false
            linkErrorLabel.stringValue = linkError
            linkErrorLabel.frame = CGRect(x: pad, y: y, width: inner, height: 28)
            y += 32
          } else {
            linkErrorLabel.isHidden = true
          }
        } else {
          linkErrorLabel.isHidden = true
        }

        pinMap.isHidden = !showingMap
        if showingMap {
          pinMap.update(pin: customPin, authorized: locator.isAuthorized)
          pinMap.frame = CGRect(x: pad, y: y, width: inner, height: 170)
          y += 178
        }

        let size = CGSize(width: width, height: y + pad)
        root.frame.size = size
        preferredContentSize = size
      }

      private var placeGroups: [JournalControls.Group] {
        var groups = [JournalControls.Group]()
        if !current.isEmpty {
          groups.append(.init(heading: String(localized: "Attached places"), rows: current.map(attached)))
        }
        if !searcher.completions.isEmpty {
          let rows = searcher.completions.map { completion in
            JournalControls.Row(
              choice: JournalControls.Choice(
                label: completion.title,
                title: completion.title,
                subtitle: completion.subtitle.isEmpty ? nil : completion.subtitle,
                action: { [weak self] in
                  guard let self else { return }
                  let submitted = self.query
                  self.resolution?.cancel()
                  self.resolution = Task { [weak self] in
                    guard let self else { return }
                    let place = await self.searcher.resolve(completion)
                    guard !Task.isCancelled, submitted == self.query else { return }
                    self.addPlace(place)
                    self.searcher.query = ""
                    self.searchField.stringValue = ""
                  }
                }
              ),
              available: !searcher.resolving
            )
          }
          groups.append(.init(heading: String(localized: "Suggestions"), rows: rows))
        } else if !query.isEmpty {
          let title = String(localized: "Use \"\(query)\"")
          groups.append(
            .init(rows: [
              .init(
                choice: JournalControls.Choice(
                  label: title,
                  title: title,
                  symbol: "plus.circle.fill",
                  tint: Kind.journal.tint,
                  action: { [weak self] in self?.submitQuery() }
                )
              )
            ])
          )
        } else {
          let rows = w.savedPlaces.prefix(6).map { place in
            JournalControls.Row(
              choice: JournalControls.Choice(
                label: place.name,
                title: place.name,
                symbol: "clock.arrow.circlepath",
                action: { [weak self] in
                  var copy = place
                  copy.id = UUID().uuidString
                  copy.recordedAt = Date()
                  self?.addPlace(copy)
                }
              )
            )
          }
          if !rows.isEmpty {
            groups.append(.init(heading: String(localized: "Recent places"), rows: rows))
          }
        }
        return groups
      }

      private func attached(_ place: PlaceEntry) -> JournalControls.Row {
        let open = String(localized: "Open in \(MapProviderAdapter.preferredProvider.displayName)")
        let menus = ExternalMapProvider.allCases.map { provider in
          JournalControls.Choice.Item(
            title: String(localized: "Open in \(provider.displayName)"),
            symbol: provider.systemImage
          ) {
            MapProviderAdapter.open(place, provider: provider)
          }
        }
        return .init(
          choice: JournalControls.Choice(
            label: "\(place.name), \(open)",
            title: place.name,
            subtitle: place.address,
            symbol: "mappin.circle.fill",
            tint: Kind.journal.tint,
            action: { MapProviderAdapter.open(place) }
          ),
          help: open,
          accessories: [
            JournalControls.Choice(
              label: String(localized: "Choose map app"),
              title: "",
              symbol: "chevron.down",
              items: menus
            ),
            JournalControls.Choice(
              label: String(localized: "Remove location"),
              title: "",
              symbol: "xmark.circle.fill",
              action: { [weak self] in self?.removePlace(place) }
            ),
          ]
        )
      }

      private func addPlace(_ place: PlaceEntry) {
        guard isEditable else { return }
        var list = current
        if let idx = list.firstIndex(where: { $0.name.caseInsensitiveCompare(place.name) == .orderedSame }) {
          list[idx] = place
        } else {
          list.append(place)
        }
        w.setPlaces(list, for: currentRow)
      }

      private func removePlace(_ place: PlaceEntry) {
        if place.latitude == customPin?.latitude && place.longitude == customPin?.longitude {
          customPin = nil
        }
        let list = current.filter { $0.id != place.id }
        w.setPlaces(list, for: currentRow)
      }
    }
  #else
    @MainActor final class PlacePicker: UIViewController, UITextFieldDelegate {
      private let w: Diary
      private let rowID: UUID
      private let fallbackRow: Entry
      private let searcher = PlaceSearchModel()
      private let locator = CurrentLocationModel()
      private var showingMap = false
      private var customPin: CLLocationCoordinate2D?
      private var linkText = ""
      private var showingLinkInput = false
      private var linkError: String?
      private var resolution: Task<Void, Never>?
      private var cancellables = Set<AnyCancellable>()

      private let scroll = UIScrollView()
      private let stack = UIStackView()
      private let searchField = UISearchTextField()
      private let spinner = UIActivityIndicatorView(style: .medium)
      private lazy var locateButton = UIButton(type: .system)
      private let locatorErrorLabel = UILabel()
      private lazy var settingsButton = UIButton(type: .system)
      private let groupsSurface = JournalControls.Surface(frame: .zero)
      private var groupsHeight: NSLayoutConstraint?
      private lazy var mapToggleButton = UIButton(type: .system)
      private lazy var pasteLinkButton = UIButton(type: .system)
      private let linkRow = UIStackView()
      private let linkField = UITextField()
      private lazy var addLinkButton = UIButton(type: .system)
      private let linkErrorLabel = UILabel()
      private lazy var pinMap: JournalPinMap = {
        let map = JournalPinMap(pin: nil, authorized: false) { [weak self] point in
          guard let self else { return }
          self.customPin = point
          let name = self.query.isEmpty ? "Pinned Location" : self.query
          self.addPlace(
            PlaceEntry(name: name, latitude: point.latitude, longitude: point.longitude, recordedAt: Date())
          )
        }
        map.layer.cornerRadius = 8
        map.clipsToBounds = true
        map.translatesAutoresizingMaskIntoConstraints = false
        map.heightAnchor.constraint(equalToConstant: 170).isActive = true
        return map
      }()

      init(w: Diary, row: Entry) {
        self.w = w
        self.rowID = row.id
        self.fallbackRow = row
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "Location")
      }

      required init?(coder: NSCoder) { nil }

      private var currentRow: Entry { w.item(rowID) ?? fallbackRow }
      private var current: [PlaceEntry] { w.item(rowID)?.resolvedPlaces ?? [] }
      private var query: String { searcher.query.trimmingCharacters(in: .whitespacesAndNewlines) }
      private var isEditable: Bool { w.item(rowID)?.trashed == false && !Privacy.shared.locked }

      override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HaruColors.surfaceBase
        navigationItem.rightBarButtonItem = UIBarButtonItem(
          barButtonSystemItem: .done,
          target: self,
          action: #selector(closeSelf)
        )

        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
          scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
          scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
          scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
          scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
          stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
          stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 16),
          stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -16),
          stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
        ])

        let searchRow = UIStackView(arrangedSubviews: [searchField, spinner])
        searchRow.axis = .horizontal
        searchRow.spacing = 8
        searchField.placeholder = String(localized: "Search place or address…")
        searchField.returnKeyType = .done
        searchField.delegate = self
        searchField.addTarget(self, action: #selector(searchChanged), for: .editingChanged)
        spinner.hidesWhenStopped = true
        stack.addArrangedSubview(searchRow)

        var locateCfg = UIButton.Configuration.filled()
        locateCfg.baseBackgroundColor = Kind.journal.tint.withAlphaComponent(0.1)
        locateCfg.baseForegroundColor = Kind.journal.tint
        locateCfg.image = UIImage(systemName: "location.fill")
        locateCfg.imagePadding = 8
        locateCfg.cornerStyle = .medium
        locateButton.configuration = locateCfg
        locateButton.contentHorizontalAlignment = .leading
        locateButton.addTarget(self, action: #selector(requestLocation), for: .touchUpInside)
        stack.addArrangedSubview(locateButton)

        locatorErrorLabel.font = .preferredFont(forTextStyle: .caption2)
        locatorErrorLabel.textColor = HaruColors.textSecondary
        locatorErrorLabel.numberOfLines = 0
        stack.addArrangedSubview(locatorErrorLabel)

        settingsButton.setTitle(String(localized: "Open Settings"), for: .normal)
        settingsButton.tintColor = Kind.journal.tint
        settingsButton.contentHorizontalAlignment = .leading
        settingsButton.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        stack.addArrangedSubview(settingsButton)

        groupsSurface.translatesAutoresizingMaskIntoConstraints = false
        let hConstraint = groupsSurface.heightAnchor.constraint(equalToConstant: 0)
        hConstraint.isActive = true
        groupsHeight = hConstraint
        stack.addArrangedSubview(groupsSurface)

        let actionsRow = UIStackView(arrangedSubviews: [mapToggleButton, pasteLinkButton])
        actionsRow.axis = .horizontal
        actionsRow.spacing = 12
        actionsRow.distribution = .fillEqually

        var mapCfg = UIButton.Configuration.tinted()
        mapCfg.image = UIImage(systemName: "map")
        mapCfg.imagePadding = 6
        mapCfg.baseBackgroundColor = HaruColors.surfaceSecondary
        mapCfg.baseForegroundColor = HaruColors.textPrimary
        mapToggleButton.configuration = mapCfg
        mapToggleButton.addTarget(self, action: #selector(toggleMap), for: .touchUpInside)

        var linkCfg = UIButton.Configuration.tinted()
        linkCfg.title = String(localized: "Paste map link")
        linkCfg.image = UIImage(systemName: "link")
        linkCfg.imagePadding = 6
        linkCfg.baseBackgroundColor = HaruColors.surfaceSecondary
        linkCfg.baseForegroundColor = HaruColors.textPrimary
        pasteLinkButton.configuration = linkCfg
        pasteLinkButton.accessibilityLabel = String(localized: "Paste map link")
        pasteLinkButton.addTarget(self, action: #selector(toggleLinkInput), for: .touchUpInside)

        stack.addArrangedSubview(actionsRow)

        linkRow.axis = .horizontal
        linkRow.spacing = 8
        linkField.borderStyle = .roundedRect
        linkField.placeholder = "Naver, Kakao, Google, or Apple Maps URL…"
        linkField.accessibilityLabel = String(localized: "Map URL")
        linkField.keyboardType = .URL
        linkField.autocapitalizationType = .none
        linkField.autocorrectionType = .no
        linkField.returnKeyType = .done
        linkField.delegate = self
        linkField.addTarget(self, action: #selector(linkChanged), for: .editingChanged)

        addLinkButton.setTitle(String(localized: "Add"), for: .normal)
        addLinkButton.accessibilityLabel = String(localized: "Add")
        addLinkButton.tintColor = Kind.journal.tint
        addLinkButton.setContentHuggingPriority(.required, for: .horizontal)
        addLinkButton.addTarget(self, action: #selector(submitLinkAction), for: .touchUpInside)

        linkRow.addArrangedSubview(linkField)
        linkRow.addArrangedSubview(addLinkButton)
        stack.addArrangedSubview(linkRow)

        linkErrorLabel.font = .preferredFont(forTextStyle: .caption1)
        linkErrorLabel.textColor = HaruColors.validationError
        linkErrorLabel.numberOfLines = 0
        stack.addArrangedSubview(linkErrorLabel)

        stack.addArrangedSubview(pinMap)

        searcher.onChange = { [weak self] in self?.rebuild() }
        locator.onChange = { [weak self] in self?.rebuild() }

        w.objectWillChange
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.rebuild() }
          .store(in: &cancellables)
        Privacy.shared.$locked
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.rebuild() }
          .store(in: &cancellables)
        rebuild()
      }

      override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        resolution?.cancel()
        resolution = nil
        locator.cancel()
        searcher.cancel()
      }

      @objc private func closeSelf() { dismiss(animated: true) }
      @objc private func clearAll() {
        customPin = nil
        w.setPlaces([], for: currentRow)
      }
      @objc private func openSettings() { locator.openLocationSettings() }
      @objc private func toggleMap() {
        showingMap.toggle()
        rebuild()
      }
      @objc private func toggleLinkInput() {
        showingLinkInput.toggle()
        rebuild()
      }
      @objc private func searchChanged() {
        resolution?.cancel()
        searcher.query = searchField.text ?? ""
      }
      @objc private func linkChanged() {
        linkText = linkField.text ?? ""
        linkError = nil
        rebuild()
      }
      @objc private func submitLinkAction() { submitLink() }

      @objc private func requestLocation() {
        locator.requestCurrentLocation { [weak self] place in
          guard let self else { return }
          if let lat = place.latitude, let lon = place.longitude, place.hasCoordinate {
            self.customPin = CLLocationCoordinate2D(latitude: lat, longitude: lon)
          }
          self.addPlace(place)
        }
      }

      func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === searchField {
          submitQuery()
        } else if textField === linkField {
          submitLink()
        }
        textField.resignFirstResponder()
        return true
      }

      private func submitQuery() {
        guard !query.isEmpty else { return }
        addPlace(MapProviderAdapter.parseSharedLink(query) ?? PlaceEntry(name: query, recordedAt: Date()))
        searcher.query = ""
        searchField.text = ""
      }

      private func submitLink() {
        guard let place = MapProviderAdapter.parseSharedLink(linkText) else {
          linkError = "Paste a valid Naver Map, KakaoMap, Google Maps, or Apple Maps link."
          rebuild()
          return
        }
        addPlace(place)
        linkText = ""
        linkField.text = ""
        linkError = nil
        showingLinkInput = false
        rebuild()
      }

      private func rebuild() {
        let enabled = isEditable
        navigationItem.leftBarButtonItem = current.isEmpty ? nil : UIBarButtonItem(
          title: String(localized: "Clear"),
          style: .plain,
          target: self,
          action: #selector(clearAll)
        )
        navigationItem.leftBarButtonItem?.tintColor = Kind.journal.tint
        navigationItem.leftBarButtonItem?.isEnabled = enabled

        searchField.isEnabled = enabled
        if searcher.resolving { spinner.startAnimating() } else { spinner.stopAnimating() }

        let locateTitle = locator.locating
          ? String(localized: "Getting current location…")
          : String(localized: "Use Current Location")
        locateButton.configuration?.title = locateTitle
        locateButton.accessibilityLabel = locateTitle
        locateButton.isEnabled = enabled && !locator.locating

        locatorErrorLabel.text = locator.errorMessage
        locatorErrorLabel.isHidden = locator.errorMessage == nil
        settingsButton.isHidden = !locator.needsSettings

        let groups = placeGroups
        if !groups.isEmpty {
          groupsSurface.isHidden = false
          groupsSurface.update(
            JournalControls(groups: groups),
            enabled: enabled,
            rtl: view.effectiveUserInterfaceLayoutDirection == .rightToLeft
          )
          groupsHeight?.constant = min(220, groupsSurface.preferredHeight)
        } else {
          groupsSurface.isHidden = true
          groupsHeight?.constant = 0
        }

        let mapTitle = showingMap ? String(localized: "Hide map") : String(localized: "Pick on map")
        mapToggleButton.configuration?.title = mapTitle
        mapToggleButton.accessibilityLabel = mapTitle
        mapToggleButton.isEnabled = enabled
        pasteLinkButton.isEnabled = enabled

        linkRow.isHidden = !showingLinkInput
        linkField.isEnabled = enabled
        addLinkButton.isEnabled = enabled && !linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        linkErrorLabel.text = linkError
        linkErrorLabel.isHidden = !showingLinkInput || linkError == nil

        pinMap.isHidden = !showingMap
        if showingMap {
          pinMap.update(pin: customPin, authorized: locator.isAuthorized)
        }
      }

      private var placeGroups: [JournalControls.Group] {
        var groups = [JournalControls.Group]()
        if !current.isEmpty {
          groups.append(.init(heading: String(localized: "Attached places"), rows: current.map(attached)))
        }
        if !searcher.completions.isEmpty {
          let rows = searcher.completions.map { completion in
            JournalControls.Row(
              choice: JournalControls.Choice(
                label: completion.title,
                title: completion.title,
                subtitle: completion.subtitle.isEmpty ? nil : completion.subtitle,
                action: { [weak self] in
                  guard let self else { return }
                  let submitted = self.query
                  self.resolution?.cancel()
                  self.resolution = Task { [weak self] in
                    guard let self else { return }
                    let place = await self.searcher.resolve(completion)
                    guard !Task.isCancelled, submitted == self.query else { return }
                    self.addPlace(place)
                    self.searcher.query = ""
                    self.searchField.text = ""
                  }
                }
              ),
              available: !searcher.resolving
            )
          }
          groups.append(.init(heading: String(localized: "Suggestions"), rows: rows))
        } else if !query.isEmpty {
          let title = String(localized: "Use \"\(query)\"")
          groups.append(
            .init(rows: [
              .init(
                choice: JournalControls.Choice(
                  label: title,
                  title: title,
                  symbol: "plus.circle.fill",
                  tint: Kind.journal.tint,
                  action: { [weak self] in self?.submitQuery() }
                )
              )
            ])
          )
        } else {
          let rows = w.savedPlaces.prefix(6).map { place in
            JournalControls.Row(
              choice: JournalControls.Choice(
                label: place.name,
                title: place.name,
                symbol: "clock.arrow.circlepath",
                action: { [weak self] in
                  var copy = place
                  copy.id = UUID().uuidString
                  copy.recordedAt = Date()
                  self?.addPlace(copy)
                }
              )
            )
          }
          if !rows.isEmpty {
            groups.append(.init(heading: String(localized: "Recent places"), rows: rows))
          }
        }
        return groups
      }

      private func attached(_ place: PlaceEntry) -> JournalControls.Row {
        let open = String(localized: "Open in \(MapProviderAdapter.preferredProvider.displayName)")
        let menus = ExternalMapProvider.allCases.map { provider in
          JournalControls.Choice.Item(
            title: String(localized: "Open in \(provider.displayName)"),
            symbol: provider.systemImage
          ) {
            MapProviderAdapter.open(place, provider: provider)
          }
        }
        return .init(
          choice: JournalControls.Choice(
            label: "\(place.name), \(open)",
            title: place.name,
            subtitle: place.address,
            symbol: "mappin.circle.fill",
            tint: Kind.journal.tint,
            action: { MapProviderAdapter.open(place) }
          ),
          help: open,
          accessories: [
            JournalControls.Choice(
              label: String(localized: "Choose map app"),
              title: "",
              symbol: "chevron.down",
              items: menus
            ),
            JournalControls.Choice(
              label: String(localized: "Remove location"),
              title: "",
              symbol: "xmark.circle.fill",
              action: { [weak self] in self?.removePlace(place) }
            ),
          ]
        )
      }

      private func addPlace(_ place: PlaceEntry) {
        guard isEditable else { return }
        var list = current
        if let idx = list.firstIndex(where: { $0.name.caseInsensitiveCompare(place.name) == .orderedSame }) {
          list[idx] = place
        } else {
          list.append(place)
        }
        w.setPlaces(list, for: currentRow)
      }

      private func removePlace(_ place: PlaceEntry) {
        if place.latitude == customPin?.latitude && place.longitude == customPin?.longitude {
          customPin = nil
        }
        let list = current.filter { $0.id != place.id }
        w.setPlaces(list, for: currentRow)
      }
    }
  #endif
#endif
