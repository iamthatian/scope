import Combine
import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

enum HaruReviewPeriod: String, CaseIterable, Hashable {
  case day = "Day"
  case week = "Week"
  case month = "Month"
  case year = "Year"

  func interval(containing date: Date, calendar: Calendar = .current) -> DateInterval {
    let component: Calendar.Component = switch self {
    case .day: .day
    case .week: .weekOfYear
    case .month: .month
    case .year: .year
    }
    return calendar.dateInterval(of: component, for: date)
      ?? DateInterval(start: date, duration: 86400)
  }

  func step(_ date: Date, by delta: Int, calendar: Calendar = .current) -> Date {
    let component: Calendar.Component = switch self {
    case .day: .day
    case .week: .weekOfYear
    case .month: .month
    case .year: .year
    }
    return calendar.date(byAdding: component, value: delta, to: date) ?? date
  }

  func label(for date: Date, calendar: Calendar = .current) -> String {
    let range = interval(containing: date, calendar: calendar)
    switch self {
    case .day:
      if calendar.isDateInToday(date) { return String(localized: "Today") }
      if calendar.isDateInYesterday(date) { return String(localized: "Yesterday") }
      return date.formatted(.dateTime.month(.abbreviated).day().year())
    case .week:
      let end = calendar.date(byAdding: .day, value: -1, to: range.end) ?? range.end
      let startStr = range.start.formatted(.dateTime.month(.abbreviated).day())
      let endStr = calendar.isDate(range.start, equalTo: end, toGranularity: .month)
        ? end.formatted(.dateTime.day())
        : end.formatted(.dateTime.month(.abbreviated).day())
      return "\(startStr) – \(endStr)"
    case .month:
      return date.formatted(.dateTime.month(.wide).year())
    case .year:
      return date.formatted(.dateTime.year())
    }
  }
}

#if os(macOS)

  /// Native AppKit floating action bar pill used for bulk selection in Notes, Journal, and Trash.
  final class FloatingSelectionBarView: NSView {
    private let countLabel = NSTextField(labelWithString: "")
    private let actionsStack = NSStackView()
    private let clearButton = HaruTooltipNSButton(frame: .zero)
    private let tint: NSColor
    private let onClear: () -> Void

    override var isFlipped: Bool { true }

    init(tint: NSColor, onClear: @escaping () -> Void) {
      self.tint = tint
      self.onClear = onClear
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = 14
      layer?.cornerCurve = .continuous
      layer?.borderWidth = 1
      shadow = {
        let s = NSShadow()
        s.shadowBlurRadius = 12
        s.shadowOffset = NSSize(width: 0, height: -2)
        s.shadowColor = HaruColors.blackOverlay(opacity: 0.14)
        return s
      }()

      let row = NSStackView()
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = 6
      row.translatesAutoresizingMaskIntoConstraints = false
      addSubview(row)
      NSLayoutConstraint.activate([
        row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
        row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
        row.centerYAnchor.constraint(equalTo: centerYAnchor),
      ])

      countLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
      countLabel.textColor = tint
      countLabel.setContentHuggingPriority(.required, for: .horizontal)

      let sep1 = makeVerticalSeparator()
      actionsStack.orientation = .horizontal
      actionsStack.alignment = .centerY
      actionsStack.spacing = 2
      let sep2 = makeVerticalSeparator()

      clearButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "Clear selection"))
      clearButton.isBordered = false
      clearButton.contentTintColor = HaruColors.textSecondary
      clearButton.haruTip = HaruTooltipContent(title: String(localized: "Clear selection"))
      clearButton.setAccessibilityLabel(String(localized: "Clear selection"))
      clearButton.target = self
      clearButton.action = #selector(clearTapped)
      clearButton.widthAnchor.constraint(equalToConstant: 26).isActive = true
      clearButton.heightAnchor.constraint(equalToConstant: 26).isActive = true

      row.addArrangedSubview(countLabel)
      row.addArrangedSubview(sep1)
      row.addArrangedSubview(actionsStack)
      row.addArrangedSubview(sep2)
      row.addArrangedSubview(clearButton)
      updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic FloatingSelectionBarView") }

    private func makeVerticalSeparator() -> NSView {
      let sep = NSView()
      sep.wantsLayer = true
      sep.layer?.backgroundColor = HaruColors.borderSubtle.cgColor
      sep.widthAnchor.constraint(equalToConstant: 1).isActive = true
      sep.heightAnchor.constraint(equalToConstant: 18).isActive = true
      return sep
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateAppearance()
    }

    private func updateAppearance() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = HaruColors.surfacePopover.cgColor
        layer?.borderColor = HaruColors.borderSubtle.cgColor
      }
    }

    func setCountText(_ text: String) {
      countLabel.stringValue = text
    }

    func setActionViews(_ views: [NSView]) {
      actionsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
      for v in views { actionsStack.addArrangedSubview(v) }
    }

    @objc private func clearTapped() { onClear() }
  }

  final class SuiteFloatingSelectionBar<Record: Entity>: NSView {
    private let library: Library<Record>
    private let fixedRows: [Record]?
    private var subscription: AnyCancellable?
    private lazy var bar = FloatingSelectionBarView(tint: library.kind.tint) { [weak library] in
      library?.endSelection()
    }

    override var isFlipped: Bool { true }

    init(library: Library<Record>, rows: [Record]? = nil) {
      self.library = library
      self.fixedRows = rows
      super.init(frame: .zero)
      addSubview(bar)
      subscription = library.objectWillChange
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.refresh() }
      refresh()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic SuiteFloatingSelectionBar") }

    override func layout() {
      super.layout()
      let desiredWidth = min(max(240, bar.fittingSize.width + 16), max(240, bounds.width - 12))
      let barHeight: CGFloat = 42
      bar.frame = CGRect(
        x: round((bounds.width - desiredWidth) / 2),
        y: round((bounds.height - barHeight) / 2),
        width: desiredWidth,
        height: barHeight
      )
    }

    private var currentRows: [Record] { fixedRows ?? library.visible }
    private var selected: [Record] { currentRows.filter { library.selection.contains($0.id) } }

    func refresh() {
      let rows = currentRows
      let sel = selected
      let allSelected = !rows.isEmpty && sel.count == rows.count
      bar.setCountText(String(localized: "\(sel.count) selected"))

      var controls = [NSView]()

      let moveBtn = DesktopButton("folder", label: String(localized: "Move"), tint: HaruColors.textPrimary) {}
      moveBtn.run = { [weak self, weak moveBtn] in
        guard let self, let moveBtn else { return }
        moveBtn.presentActions { menu in
          let targets = self.selected
          menu.add(String(localized: "Unfiled"), "tray") {
            _ = self.library.organize(targets, "move")
          }
          for group in self.library.catalog.groups(self.library.kind.primary) {
            menu.add(self.library.catalog.label(group.id), "folder") {
              _ = self.library.organize(targets, "move", name: group.id)
            }
          }
        }
      }
      controls.append(moveBtn)

      if !library.catalog.groups(.tag).isEmpty {
        let tagBtn = DesktopButton("number", label: library.kind.tagPluralTitle, tint: HaruColors.textPrimary) {}
        tagBtn.run = { [weak self, weak tagBtn] in
          guard let self, let tagBtn else { return }
          tagBtn.presentActions { menu in
            let targets = self.selected
            for tag in self.library.catalog.groups(.tag) {
              menu.add(String(localized: "Add \(self.library.catalog.label(tag.id))"), "plus") {
                _ = self.library.organize(targets, "tag", name: tag.id)
              }
            }
            menu.separator()
            for tag in self.library.catalog.groups(.tag) {
              menu.add(String(localized: "Remove \(self.library.catalog.label(tag.id))"), "minus") {
                _ = self.library.organize(targets, "untag", name: tag.id)
              }
            }
          }
        }
        controls.append(tagBtn)
      }

      let exportBtn = DesktopButton("square.and.arrow.up", label: String(localized: "Export"), tint: HaruColors.textPrimary) { [weak self] in
        guard let self else { return }
        self.library.export(only: self.selected)
      }
      controls.append(exportBtn)

      let moreBtn = DesktopButton("ellipsis", label: String(localized: "More actions"), tint: HaruColors.textPrimary) {}
      moreBtn.run = { [weak self, weak moreBtn] in
        guard let self, let moreBtn else { return }
        moreBtn.presentActions { menu in
          let rows = self.currentRows
          let targets = self.selected
          menu.add(allSelected ? String(localized: "Deselect all") : String(localized: "Select all"), "checkmark.square") {
            if allSelected { self.library.endSelection() } else { self.library.selectAll(rows) }
          }
          menu.add(String(localized: "Invert selection"), "arrow.triangle.2.circlepath") {
            self.library.invertSelection(rows)
          }
          menu.separator()
          menu.add(String(localized: "Move to Trash"), "trash", destructive: true) {
            _ = self.library.organize(targets, "trash")
          }
        }
      }
      controls.append(moreBtn)

      bar.setActionViews(controls)
      needsLayout = true
    }
  }

#else

  /// Native UIKit floating action bar used for bulk selection on iOS.
  final class FloatingSelectionBarView: UIView {
    private let countLabel = UILabel()
    private let selectAllButton = UIButton(type: .system)
    private let clearButton = UIButton(type: .system)
    private let actionsRow = UIStackView()
    private let onSelectAll: () -> Void
    private let onClear: () -> Void

    init(tint: UIColor, onSelectAll: @escaping () -> Void, onClear: @escaping () -> Void) {
      self.onSelectAll = onSelectAll
      self.onClear = onClear
      super.init(frame: .zero)
      backgroundColor = HaruColors.surfacePopover
      layer.cornerRadius = 18
      layer.cornerCurve = .continuous
      layer.borderWidth = 1
      layer.borderColor = HaruColors.borderSubtle.cgColor

      let outer = UIStackView()
      outer.axis = .vertical
      outer.spacing = 6
      outer.translatesAutoresizingMaskIntoConstraints = false
      addSubview(outer)
      NSLayoutConstraint.activate([
        outer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
        outer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
        outer.topAnchor.constraint(equalTo: topAnchor, constant: 10),
        outer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
      ])

      let topRow = UIStackView()
      topRow.axis = .horizontal
      topRow.alignment = .center
      topRow.spacing = 12

      countLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
      countLabel.textColor = tint

      selectAllButton.tintColor = tint
      selectAllButton.titleLabel?.font = HaruTypography.compactControlMedium
      selectAllButton.addAction(UIAction { [weak self] _ in self?.onSelectAll() }, for: .touchUpInside)

      clearButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
      clearButton.tintColor = HaruColors.textSecondary
      clearButton.accessibilityLabel = String(localized: "Clear selection")
      clearButton.addAction(UIAction { [weak self] _ in self?.onClear() }, for: .touchUpInside)

      topRow.addArrangedSubview(countLabel)
      topRow.addArrangedSubview(UIView())
      topRow.addArrangedSubview(selectAllButton)
      topRow.addArrangedSubview(clearButton)
      outer.addArrangedSubview(topRow)

      let divider = UIView()
      divider.backgroundColor = HaruColors.borderSubtle
      divider.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
      outer.addArrangedSubview(divider)

      actionsRow.axis = .horizontal
      actionsRow.distribution = .fillEqually
      actionsRow.spacing = 4
      outer.addArrangedSubview(actionsRow)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic FloatingSelectionBarView") }

    func update(countText: String, allSelected: Bool, actions: [UIView]) {
      countLabel.text = countText
      selectAllButton.setTitle(
        allSelected ? String(localized: "Deselect all") : String(localized: "Select all"),
        for: .normal
      )
      actionsRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
      for v in actions { actionsRow.addArrangedSubview(v) }
    }
  }

  final class SuiteFloatingSelectionBar<Record: Entity>: UIView {
    private let library: Library<Record>
    private let fixedRows: [Record]?
    private var subscription: AnyCancellable?
    private lazy var bar = FloatingSelectionBarView(
      tint: library.kind.tint,
      onSelectAll: { [weak self] in
        guard let self else { return }
        let rows = self.currentRows
        let allSelected = !rows.isEmpty && self.selected.count == rows.count
        if allSelected { self.library.endSelection() } else { self.library.selectAll(rows) }
      },
      onClear: { [weak library] in library?.endSelection() }
    )

    init(library: Library<Record>, rows: [Record]? = nil) {
      self.library = library
      self.fixedRows = rows
      super.init(frame: .zero)
      bar.translatesAutoresizingMaskIntoConstraints = false
      addSubview(bar)
      NSLayoutConstraint.activate([
        bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
        bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        bar.topAnchor.constraint(equalTo: topAnchor, constant: 4),
        bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
      ])
      subscription = library.objectWillChange
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.refresh() }
      refresh()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic SuiteFloatingSelectionBar") }

    private var currentRows: [Record] { fixedRows ?? library.visible }
    private var selected: [Record] { currentRows.filter { library.selection.contains($0.id) } }

    func refresh() {
      let rows = currentRows
      let sel = selected
      let allSelected = !rows.isEmpty && sel.count == rows.count
      var buttons = [UIView]()

      let moveBtn = makeMenuButton(title: String(localized: "Move"), systemImage: "folder", menu: {
        var items = [UIAction(title: String(localized: "Unfiled"), image: UIImage(systemName: "tray")) { [weak self] _ in
          guard let self else { return }
          _ = self.library.organize(self.selected, "move")
        }]
        for group in library.catalog.groups(library.kind.primary) {
          items.append(UIAction(title: library.catalog.label(group.id), image: UIImage(systemName: "folder")) { [weak self] _ in
            guard let self else { return }
            _ = self.library.organize(self.selected, "move", name: group.id)
          })
        }
        return UIMenu(children: items)
      }())
      buttons.append(moveBtn)

      if !library.catalog.groups(.tag).isEmpty {
        let tagBtn = makeMenuButton(title: library.kind.tagPluralTitle, systemImage: "number", menu: {
          let addItems = library.catalog.groups(.tag).map { tag in
            UIAction(title: library.catalog.label(tag.id)) { [weak self] _ in
              guard let self else { return }
              _ = self.library.organize(self.selected, "tag", name: tag.id)
            }
          }
          let removeItems = library.catalog.groups(.tag).map { tag in
            UIAction(title: library.catalog.label(tag.id)) { [weak self] _ in
              guard let self else { return }
              _ = self.library.organize(self.selected, "untag", name: tag.id)
            }
          }
          return UIMenu(children: [
            UIMenu(title: String(localized: "Add \(library.kind.tagSingular)"), children: addItems),
            UIMenu(title: String(localized: "Remove \(library.kind.tagSingular)"), children: removeItems),
          ])
        }())
        buttons.append(tagBtn)
      }

      let moreBtn = makeMenuButton(title: String(localized: "More"), systemImage: "ellipsis", menu: UIMenu(children: [
        UIAction(
          title: allSelected ? String(localized: "Deselect all") : String(localized: "Select all"),
          image: UIImage(systemName: "checkmark.square")
        ) { [weak self] _ in
          guard let self else { return }
          if allSelected { self.library.endSelection() } else { self.library.selectAll(self.currentRows) }
        },
        UIAction(title: String(localized: "Invert selection"), image: UIImage(systemName: "arrow.triangle.2.circlepath")) { [weak self] _ in
          guard let self else { return }
          self.library.invertSelection(self.currentRows)
        },
        UIAction(title: String(localized: "Move to Trash"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
          guard let self else { return }
          _ = self.library.organize(self.selected, "trash")
        },
      ]))
      buttons.append(moreBtn)

      bar.update(countText: String(localized: "\(sel.count) selected"), allSelected: allSelected, actions: buttons)
    }

    private func makeMenuButton(title: String, systemImage: String, menu: UIMenu) -> UIButton {
      var config = UIButton.Configuration.plain()
      config.title = title
      config.image = UIImage(systemName: systemImage)
      config.imagePlacement = .top
      config.imagePadding = 3
      config.baseForegroundColor = HaruColors.textPrimary
      let btn = UIButton(configuration: config)
      btn.showsMenuAsPrimaryAction = true
      btn.menu = menu
      btn.heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.minHitTarget).isActive = true
      return btn
    }
  }

#endif
