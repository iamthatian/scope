import Foundation

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: - HaruColorSwatch

/// Semantic palette color entry stored by stable string identifier.
struct HaruColorSwatch: Identifiable, Hashable {
  let id: String
  let title: String
  let color: HaruColors.Native

  static let defaultPalette: [HaruColorSwatch] = HaruPaletteColor.allCases.map {
    HaruColorSwatch(id: $0.rawValue, title: $0.localizedName, color: $0.color)
  }

  static func resolve(_ id: String?, in palette: [HaruColorSwatch] = defaultPalette) -> HaruColorSwatch? {
    guard let id else { return nil }
    return palette.first { $0.id == id }
  }
}

// MARK: - HaruColorPicker

#if os(macOS)
  /// Native AppKit curated palette selector with popover swatch grid and optional reset.
  final class HaruColorPicker: NSView {
    var selectedID: String? { didSet { refreshTrigger() } }
    var palette: [HaruColorSwatch] { didSet { refreshTrigger() } }
    var onSelect: (String) -> Void
    var onClear: (() -> Void)?

    private let label: String
    private let placeholder: String
    private let variant: HaruInputVariant
    private let scale: HaruControlScale
    private let trigger: HaruSelectionTrigger
    private var popover: NSPopover?

    init(
      label: String,
      selectedID: String?,
      palette: [HaruColorSwatch] = HaruColorSwatch.defaultPalette,
      placeholder: String = "Default",
      variant: HaruInputVariant = .inline,
      scale: HaruControlScale = .compact,
      onClear: (() -> Void)? = nil,
      onSelect: @escaping (String) -> Void
    ) {
      self.label = label
      self.selectedID = selectedID
      self.palette = palette
      self.placeholder = placeholder
      self.variant = variant
      self.scale = scale
      self.onClear = onClear
      self.onSelect = onSelect
      self.trigger = HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: placeholder,
        isPlaceholder: true,
        variant: variant,
        scale: scale
      )
      super.init(frame: .zero)
      trigger.onPress = { [weak self] in self?.togglePopover() }
      trigger.translatesAutoresizingMaskIntoConstraints = false
      addSubview(trigger)
      NSLayoutConstraint.activate([
        trigger.leadingAnchor.constraint(equalTo: leadingAnchor),
        trigger.trailingAnchor.constraint(equalTo: trailingAnchor),
        trigger.topAnchor.constraint(equalTo: topAnchor),
        trigger.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      refreshTrigger()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func refreshTrigger() {
      let swatch = HaruColorSwatch.resolve(selectedID, in: palette)
      trigger.valueTitle = swatch?.title ?? placeholder
      trigger.isPlaceholder = swatch == nil
      trigger.dotColor = swatch?.color ?? HaruColors.textTertiary
      trigger.isActive = popover?.isShown ?? false
    }

    private func togglePopover() {
      if let popover, popover.isShown {
        popover.close()
        self.popover = nil
        refreshTrigger()
        return
      }
      let vc = NSViewController()
      vc.view = makePopoverContent()
      let pop = NSPopover()
      pop.behavior = .transient
      pop.contentViewController = vc
      pop.show(relativeTo: trigger.bounds, of: trigger, preferredEdge: .maxY)
      popover = pop
      refreshTrigger()
    }

    private func makePopoverContent() -> NSView {
      let root = NSStackView()
      root.orientation = .vertical
      root.alignment = .leading
      root.spacing = 10
      root.translatesAutoresizingMaskIntoConstraints = false

      var rows: [[NSView]] = []
      var currentRow: [NSView] = []
      for swatch in palette {
        let selected = swatch.id == selectedID
        let btn = NSButton(title: "", target: nil, action: nil)
        btn.isBordered = false
        btn.wantsLayer = true
        btn.toolTip = swatch.title
        btn.setAccessibilityLabel(swatch.title)
        btn.layer?.cornerRadius = 11
        btn.layer?.backgroundColor = swatch.color.cgColor
        if selected {
          btn.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
          btn.contentTintColor = HaruColors.onPrimaryAction
          btn.layer?.borderWidth = 2
          btn.layer?.borderColor = swatch.color.withAlphaComponent(0.6).cgColor
        }
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          btn.widthAnchor.constraint(equalToConstant: 24),
          btn.heightAnchor.constraint(equalToConstant: 24),
        ])
        let wrapper = HaruSwatchTarget { [weak self] in
          self?.selectedID = swatch.id
          self?.onSelect(swatch.id)
          self?.popover?.close()
          self?.popover = nil
          self?.refreshTrigger()
        }
        btn.target = wrapper
        btn.action = #selector(HaruSwatchTarget.fire)
        objc_setAssociatedObject(btn, &HaruSwatchTarget.key, wrapper, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        currentRow.append(btn)
        if currentRow.count == 6 {
          rows.append(currentRow)
          currentRow = []
        }
      }
      if !currentRow.isEmpty { rows.append(currentRow) }

      let grid = NSGridView(views: rows)
      grid.rowSpacing = 8
      grid.columnSpacing = 8
      root.addArrangedSubview(grid)

      if let onClear, selectedID != nil {
        let reset = HaruButton("Reset color", variant: .ghost, scale: .compact) { [weak self] in
          onClear()
          self?.popover?.close()
          self?.popover = nil
          self?.refreshTrigger()
        }
        root.addArrangedSubview(reset)
      }

      let container = NSView()
      container.addSubview(root)
      let pad = HaruMetrics.popoverPadding + 6
      NSLayoutConstraint.activate([
        container.widthAnchor.constraint(equalToConstant: 232),
        root.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: pad),
        root.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -pad),
        root.topAnchor.constraint(equalTo: container.topAnchor, constant: pad),
        root.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -pad),
      ])
      return container
    }
  }

  private final class HaruSwatchTarget: NSObject {
    static var key: UInt8 = 0
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func fire() { action() }
  }
#else
  /// Native UIKit curated palette selector with presented swatch grid and optional reset.
  final class HaruColorPicker: UIView {
    var selectedID: String? { didSet { refreshTrigger() } }
    var palette: [HaruColorSwatch] { didSet { refreshTrigger() } }
    var onSelect: (String) -> Void
    var onClear: (() -> Void)?

    private let label: String
    private let placeholder: String
    private let trigger: HaruSelectionTrigger

    init(
      label: String,
      selectedID: String?,
      palette: [HaruColorSwatch] = HaruColorSwatch.defaultPalette,
      placeholder: String = "Default",
      variant: HaruInputVariant = .inline,
      scale: HaruControlScale = .compact,
      onClear: (() -> Void)? = nil,
      onSelect: @escaping (String) -> Void
    ) {
      self.label = label
      self.selectedID = selectedID
      self.palette = palette
      self.placeholder = placeholder
      self.onClear = onClear
      self.onSelect = onSelect
      self.trigger = HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: placeholder,
        isPlaceholder: true,
        variant: variant,
        scale: scale
      )
      super.init(frame: .zero)
      trigger.onPress = { [weak self] in self?.presentSheet() }
      trigger.translatesAutoresizingMaskIntoConstraints = false
      addSubview(trigger)
      NSLayoutConstraint.activate([
        trigger.leadingAnchor.constraint(equalTo: leadingAnchor),
        trigger.trailingAnchor.constraint(equalTo: trailingAnchor),
        trigger.topAnchor.constraint(equalTo: topAnchor),
        trigger.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      refreshTrigger()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func refreshTrigger() {
      let swatch = HaruColorSwatch.resolve(selectedID, in: palette)
      trigger.valueTitle = swatch?.title ?? placeholder
      trigger.isPlaceholder = swatch == nil
      trigger.dotColor = swatch?.color ?? HaruColors.textTertiary
    }

    private func presentSheet() {
      guard let presenter = nearestViewController() else { return }
      let sheet = UIViewController()
      sheet.view.backgroundColor = HaruColors.surfacePopover

      let root = UIStackView()
      root.axis = .vertical
      root.spacing = 12
      root.translatesAutoresizingMaskIntoConstraints = false

      var rowStack = UIStackView()
      rowStack.axis = .horizontal
      rowStack.spacing = 10
      rowStack.distribution = .equalSpacing
      for (index, swatch) in palette.enumerated() {
        let selected = swatch.id == selectedID
        let btn = UIButton(type: .system)
        btn.backgroundColor = swatch.color
        btn.layer.cornerRadius = 16
        btn.accessibilityLabel = swatch.title
        if selected {
          btn.setImage(UIImage(systemName: "checkmark"), for: .normal)
          btn.tintColor = HaruColors.onPrimaryAction
        }
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          btn.widthAnchor.constraint(equalToConstant: 32),
          btn.heightAnchor.constraint(equalToConstant: 32),
        ])
        btn.addAction(UIAction { [weak self, weak sheet] _ in
          self?.selectedID = swatch.id
          self?.onSelect(swatch.id)
          sheet?.dismiss(animated: true)
        }, for: .touchUpInside)
        rowStack.addArrangedSubview(btn)
        if (index + 1) % 6 == 0 || index == palette.count - 1 {
          root.addArrangedSubview(rowStack)
          rowStack = UIStackView()
          rowStack.axis = .horizontal
          rowStack.spacing = 10
          rowStack.distribution = .equalSpacing
        }
      }

      if let onClear, selectedID != nil {
        let reset = HaruButton("Reset color", variant: .ghost, scale: .compact) { [weak sheet] in
          onClear()
          sheet?.dismiss(animated: true)
        }
        root.addArrangedSubview(reset)
      }

      sheet.view.addSubview(root)
      NSLayoutConstraint.activate([
        root.leadingAnchor.constraint(equalTo: sheet.view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
        root.trailingAnchor.constraint(equalTo: sheet.view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
        root.topAnchor.constraint(equalTo: sheet.view.safeAreaLayoutGuide.topAnchor, constant: 16),
      ])
      sheet.modalPresentationStyle = .pageSheet
      if let detent = sheet.sheetPresentationController {
        detent.detents = [.medium()]
      }
      presenter.present(sheet, animated: true)
    }

    private func nearestViewController() -> UIViewController? {
      var responder: UIResponder? = next
      while let current = responder {
        if let vc = current as? UIViewController { return vc }
        responder = current.next
      }
      return nil
    }
  }
#endif

// MARK: - HaruIconRegistry

/// Curated semantic icon entry mapped to an SF Symbol on Apple platforms.
struct HaruIconOption: Identifiable, Hashable, Sendable {
  let id: String
  let title: String
  let systemImage: String
  let category: String
  let keywords: [String]
}

/// Curated icon registry (never enumerates private system symbol libraries).
enum HaruIconRegistry {
  static let all: [HaruIconOption] = [
    // Work & Planning
    .init(id: "folder", title: "Folder", systemImage: "folder", category: "Work", keywords: ["project", "group"]),
    .init(id: "tray", title: "Inbox", systemImage: "tray", category: "Work", keywords: ["capture", "tasks"]),
    .init(id: "checklist", title: "Checklist", systemImage: "checklist", category: "Work", keywords: ["todo", "list"]),
    .init(id: "hammer", title: "Build", systemImage: "hammer", category: "Work", keywords: ["dev", "engineering", "tools"]),
    .init(id: "terminal", title: "Code", systemImage: "terminal", category: "Work", keywords: ["programming", "cli"]),
    .init(id: "sparkles", title: "Ideas", systemImage: "sparkles", category: "Work", keywords: ["design", "creative"]),
    .init(id: "flag", title: "Milestone", systemImage: "flag", category: "Work", keywords: ["goal", "priority"]),
    .init(id: "calendar", title: "Schedule", systemImage: "calendar", category: "Work", keywords: ["date", "plan"]),
    // Knowledge & Writing
    .init(id: "book", title: "Book", systemImage: "book.closed", category: "Notes", keywords: ["journal", "reading", "notebook"]),
    .init(id: "doc", title: "Document", systemImage: "doc.text", category: "Notes", keywords: ["note", "writing", "page"]),
    .init(id: "bookmark", title: "Bookmark", systemImage: "bookmark", category: "Notes", keywords: ["save", "reference"]),
    .init(id: "lightbulb", title: "Insight", systemImage: "lightbulb", category: "Notes", keywords: ["idea", "research"]),
    // Life & Personal
    .init(id: "house", title: "Home", systemImage: "house", category: "Personal", keywords: ["housekeeping", "family"]),
    .init(id: "heart", title: "Health", systemImage: "heart", category: "Personal", keywords: ["wellness", "fitness"]),
    .init(id: "leaf", title: "Nature", systemImage: "leaf", category: "Personal", keywords: ["calm", "walk", "garden"]),
    .init(id: "airplane", title: "Travel", systemImage: "airplane", category: "Personal", keywords: ["trip", "flight"]),
    .init(id: "camera", title: "Photography", systemImage: "camera", category: "Personal", keywords: ["film", "photos"]),
    .init(id: "music", title: "Music", systemImage: "music.note", category: "Personal", keywords: ["audio", "songs"]),
  ]

  static func resolve(_ id: String?) -> HaruIconOption? {
    guard let id else { return nil }
    return all.first { $0.id == id || $0.systemImage == id }
  }

  static func search(_ query: String, in icons: [HaruIconOption] = all) -> [HaruIconOption] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return icons }
    return icons.filter { icon in
      icon.title.localizedStandardContains(trimmed)
        || icon.category.localizedStandardContains(trimmed)
        || icon.keywords.contains { $0.localizedStandardContains(trimmed) }
    }
  }
}
