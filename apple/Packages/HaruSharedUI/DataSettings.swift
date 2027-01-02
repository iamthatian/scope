import Combine
import Foundation

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  @MainActor
  final class SyncStatusRow: NSStackView {
    private let status: DesktopSyncStatus
    private let kind: Kind
    private let action: () -> Void

    private let titleLabel = SettingsUI.label("", font: HaruTypography.input, color: HaruColors.textPrimary)
    private let lastSyncLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.textSecondary)
    private let problemLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.destructive, wrapping: true,
      selectable: true)
    private lazy var syncButton = SettingsUI.button("", style: .secondary) { [weak self] in
      self?.action()
    }
    private let unavailableLabel = SettingsUI.label(
      String(localized: "iCloud sync is unavailable in this build."),
      font: HaruTypography.input,
      color: HaruColors.textSecondary
    )
    private let topRow = NSStackView()
    private var cancellable: AnyCancellable?

    init(status: DesktopSyncStatus, kind: Kind, action: @escaping () -> Void) {
      self.status = status
      self.kind = kind
      self.action = action
      super.init(frame: .zero)
      orientation = .vertical
      alignment = .leading
      spacing = 6
      translatesAutoresizingMaskIntoConstraints = false

      let textStack = NSStackView(views: [titleLabel, lastSyncLabel])
      textStack.orientation = .vertical
      textStack.alignment = .leading
      textStack.spacing = 4

      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

      topRow.orientation = .horizontal
      topRow.alignment = .centerY
      topRow.spacing = 12
      topRow.translatesAutoresizingMaskIntoConstraints = false
      topRow.addArrangedSubview(textStack)
      topRow.addArrangedSubview(spacer)
      topRow.addArrangedSubview(syncButton)

      addArrangedSubview(topRow)
      topRow.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      topRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 38).isActive = true

      addArrangedSubview(problemLabel)
      problemLabel.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

      addArrangedSubview(unavailableLabel)
      unavailableLabel.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

      cancellable = status.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.refresh()
      }
      refresh()
    }

    required init?(coder: NSCoder) { nil }

    private func refresh() {
      let available = CloudSync.provisioned(kind)
      let enabled = available && UserDefaults.standard.bool(forKey: "HaruCloudSync")
      topRow.isHidden = !available
      unavailableLabel.isHidden = available
      if available {
        titleLabel.stringValue =
          status.busy
          ? String(localized: "Syncing…")
          : status.problem != nil
            ? String(localized: "Sync needs attention")
            : enabled ? String(localized: "Enabled") : String(localized: "Off")
        if let lastSync = status.lastSync {
          lastSyncLabel.stringValue =
            "Last synced \(lastSync.formatted(.relative(presentation: .named)))"
          lastSyncLabel.isHidden = false
        } else {
          lastSyncLabel.isHidden = true
        }
        syncButton.title =
          enabled ? String(localized: "Sync now") : String(localized: "Enable iCloud sync…")
        syncButton.isEnabled = !status.busy
        problemLabel.stringValue = status.problem ?? ""
        problemLabel.isHidden = status.problem == nil
      } else {
        problemLabel.isHidden = true
      }
    }
  }

  @MainActor
  final class DataSettings<Record: Entity>: NSStackView {
    private let library: Library<Record>
    private let status: DesktopSyncStatus
    private let sync: () -> Void
    private var hasKey = false

    private lazy var encryptionButton = SettingsUI.button("") { [weak self] in
      self?.openSecuritySheet()
    }
    private lazy var recoveryKeyButton = SettingsUI.button(String(localized: "Manage")) {
      [weak self] in
      self?.openRecoveryKeySheet()
    }
    private let backupSwitch = NSSwitch()
    private let backupNoteLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.textSecondary)
    private lazy var libraryRecoveryButton = SettingsUI.button("") { [weak self] in
      self?.openLibraryRecovery()
    }
    private let libraryRecoveryLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.textSecondary)
    private var cancellables = Set<AnyCancellable>()

    init(library: Library<Record>, status: DesktopSyncStatus, sync: @escaping () -> Void) {
      self.library = library
      self.status = status
      self.sync = sync
      super.init(frame: .zero)
      orientation = .vertical
      alignment = .leading
      spacing = HaruMetrics.Settings.pageSectionSpacing
      translatesAutoresizingMaskIntoConstraints = false

      // iCloud Sync
      let syncRow = SyncStatusRow(status: status, kind: library.kind, action: sync)
      let accountRow = SettingsUI.navigationRow(
        String(localized: "Account and sync details"), systemImage: "person.icloud"
      ) { [weak self] in
        self?.openAccountSheet()
      }
      addSection(
        SettingsSection(title: String(localized: "iCloud Sync"), content: [syncRow, accountRow]))

      // Security
      encryptionButton.setAccessibilityHelp(String(localized: "Show security details"))
      addSection(
        SettingsSection(
          title: String(localized: "Security"),
          content: [
            SettingsRow(title: String(localized: "Library encryption"), control: encryptionButton),
            SettingsRow(title: String(localized: "Recovery key"), control: recoveryKeyButton),
          ]
        ))

      // Backups
      backupSwitch.target = self
      backupSwitch.action = #selector(backupSwitchChanged)
      let manageBackupsRow = SettingsUI.navigationRow(
        String(localized: "Manage backups"), systemImage: "clock.arrow.circlepath"
      ) { [weak self] in
        self?.openBackupsSheet()
      }
      addSection(
        SettingsSection(
          title: String(localized: "Backups"),
          content: [
            SettingsRow(
              title: String(localized: "Automatic local backups"), control: backupSwitch),
            backupNoteLabel,
            manageBackupsRow,
          ]
        ))

      // Library maintenance
      addSection(
        SettingsSection(
          title: String(localized: "Library maintenance"),
          content: [
            SettingsRow(
              title: String(localized: "Library Recovery"), control: libraryRecoveryButton),
            libraryRecoveryLabel,
          ]
        ))

      // Data portability
      let importRow = SettingsUI.navigationRow(
        String(localized: "Import data"), systemImage: "square.and.arrow.down"
      ) { [weak self] in
        self?.openExchange(mode: .importing)
      }
      let exportRow = SettingsUI.navigationRow(
        String(localized: "Export data"), systemImage: "square.and.arrow.up"
      ) { [weak self] in
        self?.openExchange(mode: .exporting)
      }
      addSection(
        SettingsSection(
          title: String(localized: "Data portability"),
          content: [importRow, exportRow]
        ))

      library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.refreshUI()
      }.store(in: &cancellables)

      library.backups.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.refreshUI()
      }.store(in: &cancellables)

      checkKey()
      refreshUI()
    }

    required init?(coder: NSCoder) { nil }

    private func addSection(_ section: SettingsSection) {
      addArrangedSubview(section)
      section.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }

    private func checkKey() {
      hasKey = (try? LibraryProtection.current(library.kind)) != nil
      refreshUI()
    }

    private func refreshUI() {
      encryptionButton.title =
        hasKey && library.ready ? String(localized: "Enabled") : String(localized: "Check status")

      backupSwitch.state = library.backups.enabled ? .on : .off
      backupSwitch.isEnabled = !library.backups.busy
      if let message = library.backups.message {
        backupNoteLabel.stringValue = message
        backupNoteLabel.textColor = HaruColors.destructive
        backupNoteLabel.isHidden = false
      } else if library.backups.enabled {
        backupNoteLabel.stringValue = String(
          localized: "Keep up to seven encrypted daily snapshots on this device.")
        backupNoteLabel.textColor = HaruColors.textSecondary
        backupNoteLabel.isHidden = false
      } else {
        backupNoteLabel.isHidden = true
      }

      libraryRecoveryButton.title =
        library.needsRecovery ? String(localized: "Review…") : String(localized: "Open")
      libraryRecoveryLabel.stringValue = libraryRecoverySummary
      libraryRecoveryLabel.textColor =
        library.needsRecovery ? HaruColors.statusWaiting : HaruColors.textSecondary
    }

    private var libraryRecoverySummary: String {
      switch library.libraryHealth {
      case .healthy:
        return String(localized: "All documents verified")
      case .isolatedItems(let count):
        let noun = count == 1 ? "item needs" : "items need"
        return "\(count) \(noun) attention"
      case .readOnlyUpgrade:
        return String(localized: "Library is temporarily read-only")
      case .restoredCopy:
        return String(localized: "Viewing restored local backup")
      }
    }

    @objc private func backupSwitchChanged() {
      library.backups.enable(backupSwitch.state == .on)
    }

    private func openAccountSheet() {
      let note = SettingsUI.label(
        String(
          localized:
            "Each Haru library stays linked to the Apple Account it first synced with. If sync pauses after an account change, switch back to the original account and choose Sync now."
        ))
      let syncRow = SyncStatusRow(status: status, kind: library.kind, action: sync)
      let sheet = SettingsSheet(title: String(localized: "iCloud Sync"), content: [note, syncRow])
      sheet.onDismiss = { [weak self] in self?.checkKey() }
      SettingsUI.presentSheet(sheet, from: self)
    }

    private func openSecuritySheet() {
      let statusText = SettingsUI.label(
        hasKey && library.ready
          ? String(localized: "Your library is encrypted on this device.")
          : String(
            localized:
              "Library encryption could not be verified. Check your recovery key before continuing."
          ))
      let infoText = SettingsUI.label(
        String(
          localized:
            "The initial sync key uses iCloud Keychain. Keep encrypted backups and their recovery key separately."
        ),
        font: HaruTypography.supporting,
        color: HaruColors.textSecondary
      )
      let sheet = SettingsSheet(
        title: String(localized: "Security"),
        content: [statusText, infoText, SyncSecurityControls(kind: library.kind)]
      )
      sheet.onDismiss = { [weak self] in self?.checkKey() }
      SettingsUI.presentSheet(sheet, from: self)
    }

    private func openRecoveryKeySheet() {
      let sheet = SettingsSheet(
        title: String(localized: "Recovery key"),
        content: [ProtectionControls(library: library)]
      )
      sheet.onDismiss = { [weak self] in self?.checkKey() }
      SettingsUI.presentSheet(sheet, from: self)
    }

    private func openLibraryRecovery() {
      let controller = LibraryRecoveryView(library: library)
      SettingsUI.presentSheet(controller, from: self)
    }

    private func openBackupsSheet() {
      let sheet = SettingsSheet(
        title: String(localized: "Manage backups"),
        content: [BackupControls(state: library.backups, library: library)]
      )
      sheet.onDismiss = { [weak self] in self?.checkKey() }
      SettingsUI.presentSheet(sheet, from: self)
    }

    private func openExchange(mode: TextExchangeMode) {
      let controller = TextExchange(
        w: library,
        rows: library.items.filter { !$0.trashed },
        mode: mode
      ) { [weak self] row in
        self?.library.selected = row.id
      }
      SettingsUI.presentSheet(controller, from: self)
    }
  }
#else
  @MainActor
  final class SyncStatusRow: UIStackView {
    init(
      enabled: Bool = true,
      available: Bool = true,
      busy: Bool,
      lastSync: Date?,
      problem: String?,
      action: @escaping () -> Void
    ) {
      super.init(frame: .zero)
      axis = .vertical
      alignment = .fill
      spacing = 6
      translatesAutoresizingMaskIntoConstraints = false

      if available {
        let title = SettingsUI.label(
          busy
            ? String(localized: "Syncing…")
            : problem != nil
              ? String(localized: "Sync needs attention")
              : enabled ? String(localized: "Enabled") : String(localized: "Off"))
        let button = SettingsUI.button(
          enabled ? String(localized: "Sync now") : String(localized: "Enable iCloud sync…"),
          action: action
        )
        button.isEnabled = !busy
        addArrangedSubview(SettingsRow(title: title.text ?? "", control: button))
        if let lastSync {
          addArrangedSubview(
            SettingsUI.label(
              "Last synced \(lastSync.formatted(.relative(presentation: .named)))",
              font: HaruTypography.supporting,
              color: HaruColors.textSecondary
            ))
        }
        if let problem {
          addArrangedSubview(
            SettingsUI.label(
              problem, font: HaruTypography.supporting, color: HaruColors.destructive))
        }
      } else {
        addArrangedSubview(
          SettingsUI.label(
            String(localized: "iCloud sync is unavailable in this build."),
            font: HaruTypography.input,
            color: HaruColors.textSecondary
          ))
      }
    }

    required init(coder: NSCoder) { fatalError("Programmatic sync status row") }
  }

  @MainActor
  final class DataSettings<Record: Entity>: UIStackView {
    private let library: Library<Record>
    private let syncStatus: UIView
    private var hasKey = false

    private lazy var encryptionButton = SettingsUI.button("") { [weak self] in
      self?.openSecuritySheet()
    }
    private lazy var recoveryKeyButton = SettingsUI.button(String(localized: "Manage")) {
      [weak self] in
      self?.openRecoveryKeySheet()
    }
    private let backupSwitch = UISwitch()
    private let backupNoteLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.textSecondary)
    private lazy var libraryRecoveryButton = SettingsUI.button("") { [weak self] in
      self?.openLibraryRecovery()
    }
    private let libraryRecoveryLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.textSecondary)
    private var cancellables = Set<AnyCancellable>()

    init(library: Library<Record>, syncStatus: UIView) {
      self.library = library
      self.syncStatus = syncStatus
      super.init(frame: .zero)
      axis = .vertical
      alignment = .fill
      spacing = HaruMetrics.Settings.pageSectionSpacing
      translatesAutoresizingMaskIntoConstraints = false

      // iCloud Sync
      let accountRow = SettingsUI.navigationRow(
        String(localized: "Account and sync details"), systemImage: "person.icloud"
      ) { [weak self] in
        self?.openAccountSheet()
      }
      addArrangedSubview(
        SettingsSection(
          title: String(localized: "iCloud Sync"), content: [syncStatus, accountRow]))

      // Security
      encryptionButton.accessibilityHint = String(localized: "Show security details")
      addArrangedSubview(
        SettingsSection(
          title: String(localized: "Security"),
          content: [
            SettingsRow(title: String(localized: "Library encryption"), control: encryptionButton),
            SettingsRow(title: String(localized: "Recovery key"), control: recoveryKeyButton),
          ]
        ))

      // Backups
      backupSwitch.addAction(
        UIAction { [weak self] _ in
          guard let self else { return }
          self.library.backups.enable(self.backupSwitch.isOn)
        }, for: .valueChanged)
      let manageBackupsRow = SettingsUI.navigationRow(
        String(localized: "Manage backups"), systemImage: "clock.arrow.circlepath"
      ) { [weak self] in
        self?.openBackupsSheet()
      }
      addArrangedSubview(
        SettingsSection(
          title: String(localized: "Backups"),
          content: [
            SettingsRow(
              title: String(localized: "Automatic local backups"), control: backupSwitch),
            backupNoteLabel,
            manageBackupsRow,
          ]
        ))

      // Library maintenance
      addArrangedSubview(
        SettingsSection(
          title: String(localized: "Library maintenance"),
          content: [
            SettingsRow(
              title: String(localized: "Library Recovery"), control: libraryRecoveryButton),
            libraryRecoveryLabel,
          ]
        ))

      // Data portability
      let importRow = SettingsUI.navigationRow(
        String(localized: "Import data"), systemImage: "square.and.arrow.down"
      ) { [weak self] in
        self?.openExchange(mode: .importing)
      }
      let exportRow = SettingsUI.navigationRow(
        String(localized: "Export data"), systemImage: "square.and.arrow.up"
      ) { [weak self] in
        self?.openExchange(mode: .exporting)
      }
      addArrangedSubview(
        SettingsSection(
          title: String(localized: "Data portability"),
          content: [importRow, exportRow]
        ))

      library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.refreshUI()
      }.store(in: &cancellables)

      library.backups.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.refreshUI()
      }.store(in: &cancellables)

      checkKey()
      refreshUI()
    }

    required init(coder: NSCoder) { fatalError("Programmatic data settings") }

    private func checkKey() {
      hasKey = (try? LibraryProtection.current(library.kind)) != nil
      refreshUI()
    }

    private func refreshUI() {
      var encConfig = encryptionButton.configuration ?? .tinted()
      encConfig.title =
        hasKey && library.ready ? String(localized: "Enabled") : String(localized: "Check status")
      encryptionButton.configuration = encConfig

      backupSwitch.isOn = library.backups.enabled
      backupSwitch.isEnabled = !library.backups.busy
      if let message = library.backups.message {
        backupNoteLabel.text = message
        backupNoteLabel.textColor = HaruColors.destructive
        backupNoteLabel.isHidden = false
      } else if library.backups.enabled {
        backupNoteLabel.text = String(
          localized: "Keep up to seven encrypted daily snapshots on this device.")
        backupNoteLabel.textColor = HaruColors.textSecondary
        backupNoteLabel.isHidden = false
      } else {
        backupNoteLabel.isHidden = true
      }

      var recConfig = libraryRecoveryButton.configuration ?? .tinted()
      recConfig.title =
        library.needsRecovery ? String(localized: "Review…") : String(localized: "Open")
      libraryRecoveryButton.configuration = recConfig
      libraryRecoveryLabel.text = libraryRecoverySummary
      libraryRecoveryLabel.textColor =
        library.needsRecovery ? HaruColors.statusWaiting : HaruColors.textSecondary
    }

    private var libraryRecoverySummary: String {
      switch library.libraryHealth {
      case .healthy:
        return String(localized: "All documents verified")
      case .isolatedItems(let count):
        let noun = count == 1 ? "item needs" : "items need"
        return "\(count) \(noun) attention"
      case .readOnlyUpgrade:
        return String(localized: "Library is temporarily read-only")
      case .restoredCopy:
        return String(localized: "Viewing restored local backup")
      }
    }

    private func openAccountSheet() {
      let note = SettingsUI.label(
        String(
          localized:
            "Each Haru library stays linked to the Apple Account it first synced with. If sync pauses after an account change, switch back to the original account and choose Sync now."
        ))
      let sheet = SettingsSheet(title: String(localized: "iCloud Sync"), content: [note])
      sheet.onDismiss = { [weak self] in self?.checkKey() }
      SettingsUI.presentSheet(sheet, from: self)
    }

    private func openSecuritySheet() {
      let statusText = SettingsUI.label(
        hasKey && library.ready
          ? String(localized: "Your library is encrypted on this device.")
          : String(
            localized:
              "Library encryption could not be verified. Check your recovery key before continuing."
          ))
      let infoText = SettingsUI.label(
        String(
          localized:
            "The initial sync key uses iCloud Keychain. Keep encrypted backups and their recovery key separately."
        ),
        font: HaruTypography.supporting,
        color: HaruColors.textSecondary
      )
      let sheet = SettingsSheet(
        title: String(localized: "Security"),
        content: [statusText, infoText, SyncSecurityControls(kind: library.kind)]
      )
      sheet.onDismiss = { [weak self] in self?.checkKey() }
      SettingsUI.presentSheet(sheet, from: self)
    }

    private func openRecoveryKeySheet() {
      let sheet = SettingsSheet(
        title: String(localized: "Recovery key"),
        content: [ProtectionControls(library: library)]
      )
      sheet.onDismiss = { [weak self] in self?.checkKey() }
      SettingsUI.presentSheet(sheet, from: self)
    }

    private func openLibraryRecovery() {
      let controller = LibraryRecoveryView(library: library)
      SettingsUI.presentSheet(controller, from: self)
    }

    private func openBackupsSheet() {
      let sheet = SettingsSheet(
        title: String(localized: "Manage backups"),
        content: [BackupControls(state: library.backups, library: library)]
      )
      sheet.onDismiss = { [weak self] in self?.checkKey() }
      SettingsUI.presentSheet(sheet, from: self)
    }

    private func openExchange(mode: TextExchangeMode) {
      let controller = TextExchange(
        w: library,
        rows: library.items.filter { !$0.trashed },
        mode: mode
      ) { [weak self] row in
        self?.library.selected = row.id
      }
      SettingsUI.presentSheet(controller, from: self)
    }
  }
#endif
