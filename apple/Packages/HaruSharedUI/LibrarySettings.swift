import Foundation

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor
func applyHaruAppearance(_ value: String) {
  #if os(macOS)
    let next: NSAppearance? =
      switch value {
      case "dark": NSAppearance(named: .darkAqua)
      case "light": NSAppearance(named: .aqua)
      default: nil
      }
    if NSApp.appearance?.name != next?.name {
      NSApp.appearance = next
    }
  #else
    let style: UIUserInterfaceStyle =
      switch value {
      case "dark": .dark
      case "light": .light
      default: .unspecified
      }
    for scene in UIApplication.shared.connectedScenes {
      guard let windowScene = scene as? UIWindowScene else { continue }
      for window in windowScene.windows {
        window.overrideUserInterfaceStyle = style
      }
    }
  #endif
}

private enum SettingsCategory: CaseIterable {
  case general
  case tags
  case data
  #if JOURNAL
    case privacy
  #endif

  var icon: String {
    switch self {
    case .general: "gearshape"
    case .tags: "tag"
    case .data: "icloud"
    #if JOURNAL
      case .privacy: "lock"
    #endif
    }
  }

  func title(for kind: Kind) -> String {
    switch self {
    case .general: String(localized: "General")
    case .tags: kind.tagPluralTitle
    case .data: String(localized: "Sync & Data")
    #if JOURNAL
      case .privacy: String(localized: "Privacy")
    #endif
    }
  }
}

private let appearanceValues = ["system", "light", "dark"]
private let scaleValues: [Double] = [1.0, 1.15, 1.35]
private let trashRetentionOptions: [(days: Int, title: String)] = [
  (0, String(localized: "Never")),
  (30, String(localized: "After 30 days")),
  (60, String(localized: "After 60 days")),
  (90, String(localized: "After 90 days")),
]

private func trashRetentionDescription(for days: Int) -> String {
  days == 0
    ? String(localized: "Deleted items are kept indefinitely.")
    : String(localized: "Items in Trash are permanently deleted after \(days) days.")
}

#if os(macOS)
  @MainActor
  final class LibrarySettings<Record: Entity>: NSViewController {
    private let library: Library<Record>
    private let status: DesktopSyncStatus
    private let sync: () -> Void
    private var selected: SettingsCategory = .general

    private var sidebarButtons: [(SettingsCategory, SidebarCategoryButton)] = []
    private let detailContainer = NSView()
    private var currentDetail: NSView?

    init(library: Library<Record>, status: DesktopSyncStatus, sync: @escaping () -> Void) {
      self.library = library
      self.status = status
      self.sync = sync
      super.init(nibName: nil, bundle: nil)
      self.title = String(localized: "Settings")
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
      let root = SettingsSurfaceView(fill: HaruColors.surfaceBase)
      preferredContentSize = CGSize(width: 820, height: 520)
      root.frame = NSRect(origin: .zero, size: preferredContentSize)

      let sidebar = SettingsSurfaceView(fill: HaruColors.surfaceSidebar)
      sidebar.translatesAutoresizingMaskIntoConstraints = false

      let sidebarStack = NSStackView()
      sidebarStack.orientation = .vertical
      sidebarStack.alignment = .leading
      sidebarStack.spacing = 3
      sidebarStack.edgeInsets = NSEdgeInsets(top: 38, left: 10, bottom: 12, right: 10)
      sidebarStack.translatesAutoresizingMaskIntoConstraints = false

      let titleLabel = NSTextField(labelWithString: String(localized: "Settings"))
      titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
      titleLabel.textColor = HaruColors.textPrimary
      titleLabel.translatesAutoresizingMaskIntoConstraints = false

      let titleWrapper = NSView()
      titleWrapper.translatesAutoresizingMaskIntoConstraints = false
      titleWrapper.addSubview(titleLabel)
      NSLayoutConstraint.activate([
        titleLabel.leadingAnchor.constraint(
          equalTo: titleWrapper.leadingAnchor, constant: HaruMetrics.inputHorizontalPadding),
        titleLabel.trailingAnchor.constraint(equalTo: titleWrapper.trailingAnchor),
        titleLabel.topAnchor.constraint(equalTo: titleWrapper.topAnchor),
        titleLabel.bottomAnchor.constraint(equalTo: titleWrapper.bottomAnchor, constant: -10),
      ])
      sidebarStack.addArrangedSubview(titleWrapper)
      titleWrapper.widthAnchor.constraint(equalTo: sidebarStack.widthAnchor, constant: -20).isActive = true

      for category in SettingsCategory.allCases {
        let button = SidebarCategoryButton(
          title: category.title(for: library.kind),
          icon: category.icon,
          tint: library.kind.tint
        ) { [weak self] in
          self?.select(category)
        }
        sidebarButtons.append((category, button))
        sidebarStack.addArrangedSubview(button)
        button.widthAnchor.constraint(equalTo: sidebarStack.widthAnchor, constant: -20).isActive = true
      }

      sidebar.addSubview(sidebarStack)
      NSLayoutConstraint.activate([
        sidebarStack.topAnchor.constraint(equalTo: sidebar.topAnchor),
        sidebarStack.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
        sidebarStack.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
      ])

      let separator = NSView()
      separator.wantsLayer = true
      separator.translatesAutoresizingMaskIntoConstraints = false
      let sepView = SettingsSurfaceView(fill: HaruColors.borderSubtle)
      sepView.translatesAutoresizingMaskIntoConstraints = false

      detailContainer.translatesAutoresizingMaskIntoConstraints = false

      root.addSubview(sidebar)
      root.addSubview(sepView)
      root.addSubview(detailContainer)

      NSLayoutConstraint.activate([
        sidebar.topAnchor.constraint(equalTo: root.topAnchor),
        sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        sidebar.widthAnchor.constraint(equalToConstant: 192),
        sepView.topAnchor.constraint(equalTo: root.topAnchor),
        sepView.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
        sepView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        sepView.widthAnchor.constraint(equalToConstant: 1),
        detailContainer.topAnchor.constraint(equalTo: root.topAnchor),
        detailContainer.leadingAnchor.constraint(equalTo: sepView.trailingAnchor),
        detailContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        detailContainer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      ])

      view = root
      select(.general)
    }

    private func select(_ category: SettingsCategory) {
      selected = category
      for (cat, button) in sidebarButtons {
        button.isSelectedCategory = (cat == category)
      }
      currentDetail?.removeFromSuperview()
      let page = makePage(for: category)
      detailContainer.addSubview(page)
      NSLayoutConstraint.activate([
        page.topAnchor.constraint(equalTo: detailContainer.topAnchor),
        page.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
        page.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
        page.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor),
      ])
      currentDetail = page
    }

    private func makePage(for category: SettingsCategory) -> SettingsPage {
      let content: [NSView]
      switch category {
      case .general:
        content = [GeneralSettingsView(kind: library.kind)]
      case .tags:
        content = [TagSettingsView(library: library)]
      case .data:
        content = [DataSettings(library: library, status: status, sync: sync)]
      #if JOURNAL
        case .privacy:
          content = [JournalLockSettings()]
      #endif
      }
      return SettingsPage(title: category.title(for: library.kind), content: content)
    }
  }

  private final class SidebarCategoryButton: NSButton {
    private let onTap: () -> Void
    private let tint: NSColor
    private let iconView = NSImageView()
    private let titleField: NSTextField
    private var hovered = false
    private var tracking: NSTrackingArea?

    var isSelectedCategory: Bool = false {
      didSet { updateAppearance() }
    }

    init(title: String, icon: String, tint: NSColor, onTap: @escaping () -> Void) {
      self.onTap = onTap
      self.tint = tint
      self.titleField = NSTextField(labelWithString: title)
      super.init(frame: .zero)
      isBordered = false
      self.title = ""
      setAccessibilityLabel(title)
      target = self
      action = #selector(clicked)
      wantsLayer = true
      layer?.cornerRadius = HaruMetrics.surfaceRadius
      translatesAutoresizingMaskIntoConstraints = false

      iconView.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
      iconView.translatesAutoresizingMaskIntoConstraints = false

      titleField.font = HaruTypography.controlMedium
      titleField.lineBreakMode = .byTruncatingTail
      titleField.translatesAutoresizingMaskIntoConstraints = false

      addSubview(iconView)
      addSubview(titleField)

      NSLayoutConstraint.activate([
        heightAnchor.constraint(equalToConstant: 30),
        iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
        iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
        iconView.widthAnchor.constraint(equalToConstant: 16),
        iconView.heightAnchor.constraint(equalToConstant: 16),
        titleField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
        titleField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        titleField.centerYAnchor.constraint(equalTo: centerYAnchor),
      ])
      updateAppearance()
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

    override func mouseEntered(with event: NSEvent) { hovered = true; updateAppearance() }
    override func mouseExited(with event: NSEvent) { hovered = false; updateAppearance() }
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateAppearance()
    }

    private func updateAppearance() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        if isSelectedCategory {
          layer?.backgroundColor = tint.withAlphaComponent(0.14).cgColor
          iconView.contentTintColor = tint
          titleField.textColor = HaruColors.textPrimary
        } else {
          layer?.backgroundColor = (hovered ? HaruColors.surfaceHover : .clear).cgColor
          iconView.contentTintColor = HaruColors.textSecondary
          titleField.textColor = HaruColors.textPrimary
        }
      }
    }

    @objc private func clicked() { onTap() }
  }

  @MainActor
  private final class GeneralSettingsView: NSStackView {
    private let appearanceControl = NSSegmentedControl(
      labels: [
        String(localized: "System"), String(localized: "Light"), String(localized: "Dark"),
      ],
      trackingMode: .selectOne,
      target: nil,
      action: nil
    )
    private let scaleControl = NSSegmentedControl(
      labels: [
        String(localized: "Default"), String(localized: "Large"),
        String(localized: "Extra large"),
      ],
      trackingMode: .selectOne,
      target: nil,
      action: nil
    )
    private let autoCompleteSwitch = NSSwitch()
    private let trashPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let trashNoteLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.textSecondary)
    #if JOURNAL
      private let mapsPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    #endif

    init(kind: Kind) {
      super.init(frame: .zero)
      orientation = .vertical
      alignment = .leading
      spacing = HaruMetrics.Settings.pageSectionSpacing
      translatesAutoresizingMaskIntoConstraints = false

      let defaults = UserDefaults.standard
      let currentAppearance = defaults.string(forKey: "HaruAppearance") ?? "system"
      appearanceControl.selectedSegment = appearanceValues.firstIndex(of: currentAppearance) ?? 0
      appearanceControl.target = self
      appearanceControl.action = #selector(appearanceChanged)
      appearanceControl.setAccessibilityLabel(String(localized: "Theme"))

      let currentScale =
        defaults.object(forKey: "HaruEditorScale") as? Double ?? 1.0
      scaleControl.selectedSegment =
        scaleValues.enumerated().min(by: { abs($0.element - currentScale) < abs($1.element - currentScale) })?.offset
        ?? 0
      scaleControl.target = self
      scaleControl.action = #selector(scaleChanged)
      scaleControl.setAccessibilityLabel(String(localized: "Text size"))

      let card = SettingsSurfaceView(
        fill: HaruColors.surfaceInput,
        cornerRadius: HaruMetrics.popoverCornerRadius
      )
      card.translatesAutoresizingMaskIntoConstraints = false

      let cardStack = NSStackView()
      cardStack.orientation = .vertical
      cardStack.alignment = .leading
      cardStack.spacing = HaruMetrics.Settings.rowSpacing
      cardStack.edgeInsets = NSEdgeInsets(
        top: HaruMetrics.Settings.cardPadding,
        left: HaruMetrics.Settings.cardPadding,
        bottom: HaruMetrics.Settings.cardPadding,
        right: HaruMetrics.Settings.cardPadding
      )
      cardStack.translatesAutoresizingMaskIntoConstraints = false

      func addToCard(_ view: NSView) {
        cardStack.addArrangedSubview(view)
        view.widthAnchor.constraint(
          equalTo: cardStack.widthAnchor, constant: -(HaruMetrics.Settings.cardPadding * 2)
        ).isActive = true
      }

      addToCard(SettingsRow(title: String(localized: "Theme"), control: appearanceControl))
      addToCard(SettingsDivider())
      addToCard(SettingsRow(title: String(localized: "Text size"), control: scaleControl))

      if kind == .tasks {
        addToCard(SettingsDivider())
        autoCompleteSwitch.state =
          defaults.bool(forKey: Storage.autoCompleteParentKey) ? .on : .off
        autoCompleteSwitch.target = self
        autoCompleteSwitch.action = #selector(autoCompleteChanged)
        addToCard(
          SettingsRow(
            title: String(localized: "Auto-complete parent"), control: autoCompleteSwitch))
        addToCard(
          SettingsUI.label(
            String(localized: "Complete the parent task when you finish its last subtask."),
            font: HaruTypography.supporting,
            color: HaruColors.textSecondary
          ))
      }

      addToCard(SettingsDivider())
      let currentTrash = defaults.integer(forKey: "HaruTrashRetentionDays")
      for option in trashRetentionOptions {
        trashPopup.addItem(withTitle: option.title)
      }
      if let index = trashRetentionOptions.firstIndex(where: { $0.days == currentTrash }) {
        trashPopup.selectItem(at: index)
      }
      trashPopup.target = self
      trashPopup.action = #selector(trashChanged)
      trashNoteLabel.stringValue = trashRetentionDescription(for: currentTrash)
      addToCard(
        SettingsRow(title: String(localized: "Automatically empty Trash"), control: trashPopup))
      addToCard(trashNoteLabel)

      card.addSubview(cardStack)
      NSLayoutConstraint.activate([
        cardStack.topAnchor.constraint(equalTo: card.topAnchor),
        cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
        cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
      ])

      addArrangedSubview(card)
      card.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

      #if JOURNAL
        let providers = ExternalMapProvider.allCases
        for provider in providers {
          mapsPopup.addItem(withTitle: provider.displayName)
        }
        let currentMap =
          defaults.string(forKey: MapProviderAdapter.preferenceKey)
          ?? ExternalMapProvider.appleMaps.rawValue
        if let idx = providers.firstIndex(where: { $0.rawValue == currentMap }) {
          mapsPopup.selectItem(at: idx)
        }
        mapsPopup.target = self
        mapsPopup.action = #selector(mapsChanged)
        let mapsSection = SettingsSection(
          title: String(localized: "Maps"),
          content: [
            SettingsRow(
              title: String(localized: "Preferred external maps app"), control: mapsPopup),
            SettingsUI.label(
              String(
                localized:
                  "Choose which maps app opens when viewing an entry location externally (including Naver Map and KakaoMap in Korea)."
              ),
              font: HaruTypography.supporting,
              color: HaruColors.textSecondary
            ),
          ]
        )
        addArrangedSubview(mapsSection)
        mapsSection.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      #endif
    }

    required init?(coder: NSCoder) { nil }

    @objc private func appearanceChanged() {
      let idx = appearanceControl.selectedSegment
      guard appearanceValues.indices.contains(idx) else { return }
      let value = appearanceValues[idx]
      UserDefaults.standard.set(value, forKey: "HaruAppearance")
      applyHaruAppearance(value)
    }

    @objc private func scaleChanged() {
      let idx = scaleControl.selectedSegment
      guard scaleValues.indices.contains(idx) else { return }
      UserDefaults.standard.set(scaleValues[idx], forKey: "HaruEditorScale")
    }

    @objc private func autoCompleteChanged() {
      UserDefaults.standard.set(
        autoCompleteSwitch.state == .on, forKey: Storage.autoCompleteParentKey)
    }

    @objc private func trashChanged() {
      let idx = trashPopup.indexOfSelectedItem
      guard trashRetentionOptions.indices.contains(idx) else { return }
      let days = trashRetentionOptions[idx].days
      UserDefaults.standard.set(days, forKey: "HaruTrashRetentionDays")
      trashNoteLabel.stringValue = trashRetentionDescription(for: days)
    }

    #if JOURNAL
      @objc private func mapsChanged() {
        let providers = ExternalMapProvider.allCases
        let idx = mapsPopup.indexOfSelectedItem
        guard providers.indices.contains(idx) else { return }
        UserDefaults.standard.set(
          providers[idx].rawValue, forKey: MapProviderAdapter.preferenceKey)
      }
    #endif
  }
#else
  @MainActor
  final class LibrarySettings<Record: Entity>: UIViewController {
    private let library: Library<Record>
    private let syncStatus: UIView

    init(library: Library<Record>, syncStatus: UIView) {
      self.library = library
      self.syncStatus = syncStatus
      super.init(nibName: nil, bundle: nil)
      self.title = String(localized: "Settings")
    }

    required init?(coder: NSCoder) { fatalError("Programmatic library settings") }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = HaruColors.surfaceBase
      view.tintColor = library.kind.tint

      let scroll = UIScrollView()
      scroll.translatesAutoresizingMaskIntoConstraints = false
      scroll.alwaysBounceVertical = true
      view.addSubview(scroll)

      let stack = UIStackView()
      stack.axis = .vertical
      stack.alignment = .fill
      stack.spacing = HaruMetrics.inputVerticalPadding
      stack.translatesAutoresizingMaskIntoConstraints = false
      scroll.addSubview(stack)

      for category in SettingsCategory.allCases {
        let row = SettingsUI.navigationRow(
          category.title(for: library.kind), systemImage: category.icon
        ) { [weak self] in
          self?.open(category)
        }
        stack.addArrangedSubview(row)
      }

      NSLayoutConstraint.activate([
        scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
        stack.leadingAnchor.constraint(
          equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
        stack.trailingAnchor.constraint(
          equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
        stack.bottomAnchor.constraint(
          equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
        stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
      ])
    }

    private func open(_ category: SettingsCategory) {
      let content: [UIView]
      switch category {
      case .general:
        content = [GeneralSettingsView(kind: library.kind)]
      case .tags:
        content = [TagSettingsView(library: library)]
      case .data:
        content = [DataSettings(library: library, syncStatus: syncStatus)]
      #if JOURNAL
        case .privacy:
          content = [JournalLockSettings()]
      #endif
      }
      let page = SettingsPage(title: category.title(for: library.kind), content: content)
      navigationController?.pushViewController(page, animated: true)
    }
  }

  @MainActor
  private final class GeneralSettingsView: UIStackView {
    private let trashButton = UIButton(configuration: .tinted())
    private let trashNoteLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.textSecondary)
    #if JOURNAL
      private let mapsButton = UIButton(configuration: .tinted())
    #endif

    init(kind: Kind) {
      super.init(frame: .zero)
      axis = .vertical
      alignment = .fill
      spacing = HaruMetrics.Settings.pageSectionSpacing
      translatesAutoresizingMaskIntoConstraints = false

      let defaults = UserDefaults.standard

      let card = UIStackView()
      card.axis = .vertical
      card.alignment = .fill
      card.spacing = HaruMetrics.Settings.rowSpacing
      card.backgroundColor = HaruColors.surfaceInput
      card.layer.cornerRadius = HaruMetrics.popoverCornerRadius
      card.layoutMargins = UIEdgeInsets(
        top: HaruMetrics.Settings.cardPadding,
        left: HaruMetrics.Settings.cardPadding,
        bottom: HaruMetrics.Settings.cardPadding,
        right: HaruMetrics.Settings.cardPadding
      )
      card.isLayoutMarginsRelativeArrangement = true

      // Theme
      let appearanceControl = UISegmentedControl(items: [
        String(localized: "System"), String(localized: "Light"), String(localized: "Dark"),
      ])
      let currentAppearance = defaults.string(forKey: "HaruAppearance") ?? "system"
      appearanceControl.selectedSegmentIndex = appearanceValues.firstIndex(of: currentAppearance) ?? 0
      appearanceControl.accessibilityLabel = String(localized: "Theme")
      appearanceControl.addAction(
        UIAction { _ in
          let idx = appearanceControl.selectedSegmentIndex
          guard appearanceValues.indices.contains(idx) else { return }
          let value = appearanceValues[idx]
          UserDefaults.standard.set(value, forKey: "HaruAppearance")
          applyHaruAppearance(value)
        }, for: .valueChanged)
      card.addArrangedSubview(SettingsUI.label(String(localized: "Theme")))
      card.addArrangedSubview(appearanceControl)

      card.addArrangedSubview(SettingsDivider())

      // Text size
      let scaleControl = UISegmentedControl(items: [
        String(localized: "Default"), String(localized: "Large"),
        String(localized: "Extra large"),
      ])
      let currentScale = defaults.object(forKey: "HaruEditorScale") as? Double ?? 1.0
      scaleControl.selectedSegmentIndex =
        scaleValues.enumerated().min(by: { abs($0.element - currentScale) < abs($1.element - currentScale) })?.offset
        ?? 0
      scaleControl.accessibilityLabel = String(localized: "Text size")
      scaleControl.addAction(
        UIAction { _ in
          let idx = scaleControl.selectedSegmentIndex
          guard scaleValues.indices.contains(idx) else { return }
          UserDefaults.standard.set(scaleValues[idx], forKey: "HaruEditorScale")
        }, for: .valueChanged)
      card.addArrangedSubview(SettingsUI.label(String(localized: "Text size")))
      card.addArrangedSubview(scaleControl)

      if kind == .tasks {
        card.addArrangedSubview(SettingsDivider())
        let toggle = UISwitch()
        toggle.isOn = defaults.bool(forKey: Storage.autoCompleteParentKey)
        toggle.addAction(
          UIAction { _ in
            UserDefaults.standard.set(toggle.isOn, forKey: Storage.autoCompleteParentKey)
          }, for: .valueChanged)
        card.addArrangedSubview(
          SettingsRow(title: String(localized: "Auto-complete parent"), control: toggle))
        card.addArrangedSubview(
          SettingsUI.label(
            String(localized: "Complete the parent task when you finish its last subtask."),
            font: HaruTypography.supporting,
            color: HaruColors.textSecondary
          ))
      }

      card.addArrangedSubview(SettingsDivider())
      trashButton.showsMenuAsPrimaryAction = true
      rebuildTrashMenu()
      card.addArrangedSubview(
        SettingsRow(title: String(localized: "Automatically empty Trash"), control: trashButton))
      card.addArrangedSubview(trashNoteLabel)

      addArrangedSubview(card)

      #if JOURNAL
        mapsButton.showsMenuAsPrimaryAction = true
        rebuildMapsMenu()
        addArrangedSubview(
          SettingsSection(
            title: String(localized: "Maps"),
            content: [
              SettingsRow(
                title: String(localized: "Preferred external maps app"), control: mapsButton),
              SettingsUI.label(
                String(
                  localized:
                    "Choose which maps app opens when viewing an entry location externally (including Naver Map and KakaoMap in Korea)."
                ),
                font: HaruTypography.supporting,
                color: HaruColors.textSecondary
              ),
            ]
          ))
      #endif
    }

    required init(coder: NSCoder) { fatalError("Programmatic general settings") }

    private func rebuildTrashMenu() {
      let current = UserDefaults.standard.integer(forKey: "HaruTrashRetentionDays")
      trashButton.menu = UIMenu(
        children: trashRetentionOptions.map { option in
          UIAction(title: option.title, state: current == option.days ? .on : .off) {
            [weak self] _ in
            UserDefaults.standard.set(option.days, forKey: "HaruTrashRetentionDays")
            self?.rebuildTrashMenu()
          }
        })
      var config = trashButton.configuration ?? .tinted()
      config.title =
        trashRetentionOptions.first(where: { $0.days == current })?.title
        ?? String(localized: "Never")
      trashButton.configuration = config
      trashNoteLabel.text = trashRetentionDescription(for: current)
    }

    #if JOURNAL
      private func rebuildMapsMenu() {
        let current =
          UserDefaults.standard.string(forKey: MapProviderAdapter.preferenceKey)
          ?? ExternalMapProvider.appleMaps.rawValue
        mapsButton.menu = UIMenu(
          children: ExternalMapProvider.allCases.map { provider in
            UIAction(
              title: provider.displayName,
              image: UIImage(systemName: "map"),
              state: current == provider.rawValue ? .on : .off
            ) { [weak self] _ in
              UserDefaults.standard.set(
                provider.rawValue, forKey: MapProviderAdapter.preferenceKey)
              self?.rebuildMapsMenu()
            }
          })
        var config = mapsButton.configuration ?? .tinted()
        config.title =
          ExternalMapProvider.allCases.first(where: { $0.rawValue == current })?.displayName
          ?? ExternalMapProvider.appleMaps.displayName
        mapsButton.configuration = config
      }
    #endif
  }
#endif
