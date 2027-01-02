import Combine
import Foundation
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct BackupFile {
  let data: Data

  init(data: Data) { self.data = data }

  init(encrypting url: URL, kind: Kind) throws {
    guard let key = try LibraryProtection.current(kind) else {
      throw CocoaError(.fileWriteNoPermission)
    }
    data = try key.envelope(
      true, DailyBackup.readable(url, kind: kind), purpose: "backup", name: "archive-v1")
  }

  init(url: URL, kind: Kind) throws {
    data = try DailyBackup.readable(url, kind: kind)
  }
}

#if os(macOS)
  @MainActor
  final class BackupControls<Record: Entity>: NSStackView, NSTextFieldDelegate {
    private let state: BackupState<Record>
    private let library: Library<Record>

    private var restoreFile: Data?
    private let codeField = NSSecureTextField()
    private let spinner = NSProgressIndicator()
    private let messageLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.destructive)
    private lazy var retryButton = SettingsUI.button(String(localized: "Retry")) { [weak self] in
      self?.state.refresh()
    }
    private lazy var restorePromptButton = SettingsUI.button(
      String(localized: "Restore encrypted backup…")
    ) { [weak self] in
      self?.selectBackupFile()
    }
    private let restoreContainer = NSStackView()
    private lazy var importButton = SettingsUI.button(
      String(localized: "Import into empty library"), style: .primary
    ) { [weak self] in
      self?.performImport()
    }
    private lazy var cancelImportButton = SettingsUI.button(String(localized: "Cancel")) {
      [weak self] in
      self?.clearRestore()
    }
    private let snapshotsContainer = NSStackView()
    private var cancellables = Set<AnyCancellable>()
    private var renderedFiles: [URL] = []

    init(state: BackupState<Record>, library: Library<Record>) {
      self.state = state
      self.library = library
      super.init(frame: .zero)
      orientation = .vertical
      alignment = .leading
      spacing = 14
      translatesAutoresizingMaskIntoConstraints = false

      let intro = SettingsUI.label(
        String(
          localized:
            "Keeps up to seven encrypted daily snapshots on this device, including attachments and Trash. They are excluded from device backups, so save a copy elsewhere before removing Haru or this device. Encrypted copies require this device’s recovery key. Import a snapshot only into an empty local library. Haru cannot replace or restore a synced library from this screen yet."
        ),
        font: HaruTypography.supporting,
        color: HaruColors.textSecondary
      )
      addArrangedSubview(intro)
      intro.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.isDisplayedWhenStopped = false
      addArrangedSubview(spinner)

      addArrangedSubview(messageLabel)
      messageLabel.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      addArrangedSubview(retryButton)
      addArrangedSubview(restorePromptButton)

      codeField.placeholderString = String(localized: "Original device recovery key")
      codeField.setAccessibilityLabel(String(localized: "Original device recovery key"))
      codeField.delegate = self
      codeField.translatesAutoresizingMaskIntoConstraints = false

      restoreContainer.orientation = .vertical
      restoreContainer.alignment = .leading
      restoreContainer.spacing = 8
      restoreContainer.translatesAutoresizingMaskIntoConstraints = false
      restoreContainer.addArrangedSubview(codeField)
      codeField.widthAnchor.constraint(equalTo: restoreContainer.widthAnchor).isActive = true

      let restoreButtons = NSStackView(views: [importButton, cancelImportButton])
      restoreButtons.orientation = .horizontal
      restoreButtons.spacing = 8
      restoreContainer.addArrangedSubview(restoreButtons)
      addArrangedSubview(restoreContainer)
      restoreContainer.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

      snapshotsContainer.orientation = .vertical
      snapshotsContainer.alignment = .leading
      snapshotsContainer.spacing = 12
      snapshotsContainer.translatesAutoresizingMaskIntoConstraints = false
      addArrangedSubview(snapshotsContainer)
      snapshotsContainer.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

      state.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.refreshUI()
      }.store(in: &cancellables)

      NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.codeField.stringValue = ""; self?.refreshUI() }
        .store(in: &cancellables)

      if !library.recoveryOnly && !library.restoredCopy {
        state.refresh()
      }
      refreshUI()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window == nil { clearRestore() }
    }

    func controlTextDidChange(_ obj: Notification) {
      refreshUI()
    }

    private func refreshUI() {
      if state.busy {
        spinner.startAnimation(nil)
      } else {
        spinner.stopAnimation(nil)
      }

      let hasMessage = state.message != nil
      messageLabel.stringValue = state.message ?? ""
      messageLabel.isHidden = !hasMessage
      retryButton.isHidden = !hasMessage

      restoreContainer.isHidden = restoreFile == nil
      importButton.isEnabled = !codeField.stringValue.isEmpty && !state.busy

      if renderedFiles != state.files {
        renderedFiles = state.files
        for view in snapshotsContainer.arrangedSubviews {
          snapshotsContainer.removeArrangedSubview(view)
          view.removeFromSuperview()
        }

        for file in state.files {
          if let stamp = TimeInterval(file.deletingPathExtension().lastPathComponent.dropFirst(6)) {
            let title = Date(timeIntervalSince1970: stamp).formatted(
              date: .abbreviated, time: .omitted)
            let encryptedBtn = SettingsUI.button(String(localized: "Save encrypted copy…")) {
              [weak self] in
              self?.export(file, encrypted: true)
            }
            let readableBtn = SettingsUI.button(String(localized: "Export readable JSON…")) {
              [weak self] in
              self?.confirmReadableExport(file)
            }
            let row = NSStackView(views: [encryptedBtn, readableBtn])
            row.orientation = .horizontal
            row.spacing = 8
            let section = SettingsSection(title: title, content: [row])
            snapshotsContainer.addArrangedSubview(section)
            section.widthAnchor.constraint(equalTo: snapshotsContainer.widthAnchor).isActive = true
          }
        }
      }
    }

    private func selectBackupFile() {
      SettingsUI.pickFiles(from: self, types: [.data], allowsMultiple: false) { [weak self] result in
        guard let self else { return }
        do {
          guard let url = try result.get().first else { return }
          let access = url.startAccessingSecurityScopedResource()
          defer { if access { url.stopAccessingSecurityScopedResource() } }
          let data = try Data(contentsOf: url, options: .mappedIfSafe)
          guard data.starts(with: LibraryProtection.v3) else {
            throw CocoaError(.fileReadCorruptFile)
          }
          self.restoreFile = data
          self.refreshUI()
        } catch {
          self.state.message = error.localizedDescription
        }
      }
    }

    private func performImport() {
      guard let archive = restoreFile else { return }
      do {
        let key = try LibraryProtection(Record.domain, recovery: codeField.stringValue)
        let clear = try key.envelope(false, archive, purpose: "backup", name: "archive-v1")
        try library.importArchive(clear)
        clearRestore()
        state.message = nil
      } catch {
        state.message = error.localizedDescription
      }
    }

    private func clearRestore() {
      restoreFile = nil
      codeField.stringValue = ""
      refreshUI()
    }

    private func confirmReadableExport(_ file: URL) {
      SettingsUI.confirm(
        from: self,
        title: String(localized: "Export unencrypted JSON?"),
        message: String(
          localized:
            "Anyone with this file can read the snapshot, including attachments and Trash. Save an encrypted copy to keep it private."
        ),
        confirmTitle: String(localized: "Export JSON")
      ) { [weak self] in
        self?.export(file, encrypted: false)
      }
    }

    private func export(_ file: URL, encrypted: Bool) {
      do {
        let filename =
          encrypted
          ? file.deletingPathExtension().lastPathComponent + ".harubackup" : file.lastPathComponent
        let name = Record.domain.rawValue + "-" + filename
        let document =
          try encrypted
          ? BackupFile(encrypting: file, kind: Record.domain)
          : BackupFile(url: file, kind: Record.domain)
        SettingsUI.exportData(
          from: self,
          data: document.data,
          filename: name,
          type: encrypted ? .data : .json
        ) { [weak self] result in
          if case .failure(let error) = result {
            self?.state.message = error.localizedDescription
          }
        }
      } catch {
        state.message = error.localizedDescription
      }
    }
  }
#else
  @MainActor
  final class BackupControls<Record: Entity>: UIStackView {
    private let state: BackupState<Record>
    private let library: Library<Record>

    private var restoreFile: Data?
    private let codeField = UITextField()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let messageLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.destructive)
    private lazy var retryButton = SettingsUI.button(String(localized: "Retry")) { [weak self] in
      self?.state.refresh()
    }
    private lazy var restorePromptButton = SettingsUI.button(
      String(localized: "Restore encrypted backup…")
    ) { [weak self] in
      self?.selectBackupFile()
    }
    private let restoreContainer = UIStackView()
    private lazy var importButton = SettingsUI.button(
      String(localized: "Import into empty library"), style: .primary
    ) { [weak self] in
      self?.performImport()
    }
    private lazy var cancelImportButton = SettingsUI.button(String(localized: "Cancel")) {
      [weak self] in
      self?.clearRestore()
    }
    private let snapshotsContainer = UIStackView()
    private var cancellables = Set<AnyCancellable>()
    private var renderedFiles: [URL] = []

    init(state: BackupState<Record>, library: Library<Record>) {
      self.state = state
      self.library = library
      super.init(frame: .zero)
      axis = .vertical
      alignment = .fill
      spacing = 14
      translatesAutoresizingMaskIntoConstraints = false

      addArrangedSubview(
        SettingsUI.label(
          String(
            localized:
              "Keeps up to seven encrypted daily snapshots on this device, including attachments and Trash. They are excluded from device backups, so save a copy elsewhere before removing Haru or this device. Encrypted copies require this device’s recovery key. Import a snapshot only into an empty local library. Haru cannot replace or restore a synced library from this screen yet."
          ),
          font: HaruTypography.supporting,
          color: HaruColors.textSecondary
        ))

      spinner.hidesWhenStopped = true
      addArrangedSubview(spinner)
      addArrangedSubview(messageLabel)
      addArrangedSubview(retryButton)
      addArrangedSubview(restorePromptButton)

      codeField.placeholder = String(localized: "Original device recovery key")
      codeField.accessibilityLabel = String(localized: "Original device recovery key")
      codeField.isSecureTextEntry = true
      codeField.borderStyle = .roundedRect
      codeField.addTarget(self, action: #selector(codeChanged), for: .editingChanged)

      restoreContainer.axis = .vertical
      restoreContainer.alignment = .fill
      restoreContainer.spacing = 8
      restoreContainer.addArrangedSubview(codeField)
      restoreContainer.addArrangedSubview(importButton)
      restoreContainer.addArrangedSubview(cancelImportButton)
      addArrangedSubview(restoreContainer)

      snapshotsContainer.axis = .vertical
      snapshotsContainer.alignment = .fill
      snapshotsContainer.spacing = 12
      addArrangedSubview(snapshotsContainer)

      state.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.refreshUI()
      }.store(in: &cancellables)

      NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.codeField.text = ""; self?.refreshUI() }
        .store(in: &cancellables)

      if !library.recoveryOnly && !library.restoredCopy {
        state.refresh()
      }
      refreshUI()
    }

    required init(coder: NSCoder) { fatalError("Programmatic backup controls") }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil { clearRestore() }
    }

    @objc private func codeChanged() {
      refreshUI()
    }

    private func refreshUI() {
      if state.busy {
        spinner.startAnimating()
      } else {
        spinner.stopAnimating()
      }

      let hasMessage = state.message != nil
      messageLabel.text = state.message
      messageLabel.isHidden = !hasMessage
      retryButton.isHidden = !hasMessage

      restoreContainer.isHidden = restoreFile == nil
      importButton.isEnabled = !(codeField.text ?? "").isEmpty && !state.busy

      if renderedFiles != state.files {
        renderedFiles = state.files
        for view in snapshotsContainer.arrangedSubviews {
          snapshotsContainer.removeArrangedSubview(view)
          view.removeFromSuperview()
        }

        for file in state.files {
          if let stamp = TimeInterval(file.deletingPathExtension().lastPathComponent.dropFirst(6)) {
            let title = Date(timeIntervalSince1970: stamp).formatted(
              date: .abbreviated, time: .omitted)
            let encryptedBtn = SettingsUI.button(String(localized: "Save encrypted copy…")) {
              [weak self] in
              self?.export(file, encrypted: true)
            }
            let readableBtn = SettingsUI.button(String(localized: "Export readable JSON…")) {
              [weak self] in
              self?.confirmReadableExport(file)
            }
            snapshotsContainer.addArrangedSubview(
              SettingsSection(title: title, content: [encryptedBtn, readableBtn]))
          }
        }
      }
    }

    private func selectBackupFile() {
      SettingsUI.pickFiles(from: self, types: [.data], allowsMultiple: false) { [weak self] result in
        guard let self else { return }
        do {
          guard let url = try result.get().first else { return }
          let access = url.startAccessingSecurityScopedResource()
          defer { if access { url.stopAccessingSecurityScopedResource() } }
          let data = try Data(contentsOf: url, options: .mappedIfSafe)
          guard data.starts(with: LibraryProtection.v3) else {
            throw CocoaError(.fileReadCorruptFile)
          }
          self.restoreFile = data
          self.refreshUI()
        } catch {
          self.state.message = error.localizedDescription
        }
      }
    }

    private func performImport() {
      guard let archive = restoreFile else { return }
      do {
        let key = try LibraryProtection(Record.domain, recovery: codeField.text ?? "")
        let clear = try key.envelope(false, archive, purpose: "backup", name: "archive-v1")
        try library.importArchive(clear)
        clearRestore()
        state.message = nil
      } catch {
        state.message = error.localizedDescription
      }
    }

    private func clearRestore() {
      restoreFile = nil
      codeField.text = ""
      refreshUI()
    }

    private func confirmReadableExport(_ file: URL) {
      SettingsUI.confirm(
        from: self,
        title: String(localized: "Export unencrypted JSON?"),
        message: String(
          localized:
            "Anyone with this file can read the snapshot, including attachments and Trash. Save an encrypted copy to keep it private."
        ),
        confirmTitle: String(localized: "Export JSON")
      ) { [weak self] in
        self?.export(file, encrypted: false)
      }
    }

    private func export(_ file: URL, encrypted: Bool) {
      do {
        let filename =
          encrypted
          ? file.deletingPathExtension().lastPathComponent + ".harubackup" : file.lastPathComponent
        let name = Record.domain.rawValue + "-" + filename
        let document =
          try encrypted
          ? BackupFile(encrypting: file, kind: Record.domain)
          : BackupFile(url: file, kind: Record.domain)
        SettingsUI.exportData(
          from: self,
          data: document.data,
          filename: name,
          type: encrypted ? .data : .json
        ) { [weak self] result in
          if case .failure(let error) = result {
            self?.state.message = error.localizedDescription
          }
        }
      } catch {
        state.message = error.localizedDescription
      }
    }
  }
#endif
