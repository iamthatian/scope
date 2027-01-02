import Combine
import CryptoKit
import Foundation
import LocalAuthentication

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

private func syncSecurityFingerprint(_ key: Data) -> String {
  SHA256.hash(data: key).prefix(10).map { String(format: "%02X", $0) }.joined()
}

private func syncSecurityConfirmationMessage(for action: String) -> String {
  if action == "Authorize device" {
    return String(
      localized: "Compare the fingerprint on the other device before granting access to history.")
  }
  if action == "Close legacy sync" {
    return String(
      localized:
        "Make an encrypted backup and update every device first. Verified legacy records will be deleted. Later edits from old versions will not sync."
    )
  }
  return String(
    localized:
      "Save your recovery key and authorize all remaining devices first. Devices without access keep local data but cannot sync."
  )
}

#if os(macOS)
  @MainActor
  final class SyncSecurityControls: NSStackView, NSTextFieldDelegate {
    private let kind: Kind
    private var manifest: SecurityManifest?
    private var owner = false
    private var device = ""
    private var message = ""
    private var busy = false
    private var removing: Data?
    private var cancellables = Set<AnyCancellable>()
    private weak var authorizeButton: SettingsActionButton?
    private weak var recoverButton: SettingsActionButton?

    private let dynamicContainer = NSStackView()
    private let incomingField = NSTextField()
    private let recoveryField = NSSecureTextField()
    private let spinner = NSProgressIndicator()
    private let messageLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.textSecondary)

    init(kind: Kind) {
      self.kind = kind
      super.init(frame: .zero)
      orientation = .vertical
      alignment = .leading
      spacing = 10
      translatesAutoresizingMaskIntoConstraints = false

      let headerRow = NSStackView()
      headerRow.orientation = .horizontal
      headerRow.alignment = .centerY
      headerRow.spacing = 6
      let icon = NSImageView()
      icon.image = NSImage(systemSymbolName: "lock.icloud", accessibilityDescription: nil)
      icon.contentTintColor = HaruColors.textSecondary
      let title = SettingsUI.label(
        String(localized: "Sync security"),
        font: .systemFont(ofSize: 13, weight: .semibold),
        color: HaruColors.textPrimary,
        wrapping: false
      )
      headerRow.addArrangedSubview(icon)
      headerRow.addArrangedSubview(title)

      incomingField.placeholderString = String(localized: "Public enrollment key")
      incomingField.setAccessibilityLabel(String(localized: "Public enrollment key"))
      incomingField.delegate = self
      incomingField.translatesAutoresizingMaskIntoConstraints = false

      recoveryField.placeholderString = String(localized: "Original owner recovery key")
      recoveryField.setAccessibilityLabel(String(localized: "Original owner recovery key"))
      recoveryField.delegate = self
      recoveryField.translatesAutoresizingMaskIntoConstraints = false

      dynamicContainer.orientation = .vertical
      dynamicContainer.alignment = .leading
      dynamicContainer.spacing = 8
      dynamicContainer.translatesAutoresizingMaskIntoConstraints = false

      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.isDisplayedWhenStopped = false

      let section = SettingsSection(
        title: String(localized: "Sync security"),
        content: [dynamicContainer, spinner, messageLabel]
      )
      addArrangedSubview(section)
      section.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

      NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.recoveryField.stringValue = ""; self?.rebuild() }
        .store(in: &cancellables)

      rebuild()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window == nil {
        recoveryField.stringValue = ""
        updateDerivedControls()
      }
    }

    func controlTextDidChange(_ obj: Notification) {
      updateDerivedControls()
    }

    private func updateDerivedControls() {
      if let authorizeButton {
        let bytes = Data(base64Encoded: incomingField.stringValue) ?? Data()
        let valid = bytes.isEmpty ? nil : bytes
        authorizeButton.isHidden = valid == nil
        if let valid {
          authorizeButton.title = "Authorize " + syncSecurityFingerprint(valid)
        }
        authorizeButton.isEnabled = !busy && valid != nil
      }
      recoverButton?.isEnabled = !busy && !recoveryField.stringValue.isEmpty
    }

    private func rebuild() {
      authorizeButton = nil
      recoverButton = nil
      for view in dynamicContainer.arrangedSubviews {
        dynamicContainer.removeArrangedSubview(view)
        view.removeFromSuperview()
      }

      let checkButton = SettingsUI.button(String(localized: "Check security and device access")) {
        [weak self] in
        self?.run("read")
      }
      checkButton.isEnabled = !busy
      dynamicContainer.addArrangedSubview(checkButton)

      if !device.isEmpty, let key = Data(base64Encoded: device) {
        let fp = SettingsUI.label(
          "This device · " + syncSecurityFingerprint(key),
          font: .monospacedSystemFont(ofSize: 11.5, weight: .regular),
          color: HaruColors.textPrimary,
          wrapping: true,
          selectable: true
        )
        dynamicContainer.addArrangedSubview(fp)
        fp.widthAnchor.constraint(equalTo: dynamicContainer.widthAnchor).isActive = true

        let copyBtn = SettingsUI.button(String(localized: "Copy public enrollment key")) {
          [weak self] in
          guard let self else { return }
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(self.device, forType: .string)
        }
        copyBtn.isEnabled = !busy
        dynamicContainer.addArrangedSubview(copyBtn)
      }

      if let manifest {
        let policyHeader = SettingsUI.label(
          String(
            localized:
              "Key generation \(manifest.policy.epoch) · Policy \(manifest.policy.generation)"))
        let policyNote = SettingsUI.label(
          manifest.policy.epoch == 1
            ? String(
              localized:
                "iCloud Keychain enrollment is open. The first rotation limits access to the owner and explicitly authorized devices."
            )
            : String(
              localized: "Only the owner and authorized devices can receive new sync keys."),
          font: HaruTypography.supporting,
          color: HaruColors.textSecondary
        )
        dynamicContainer.addArrangedSubview(policyHeader)
        dynamicContainer.addArrangedSubview(policyNote)
        policyNote.widthAnchor.constraint(equalTo: dynamicContainer.widthAnchor).isActive = true

        if manifest.policy.phase < 2 {
          let importBtn = SettingsUI.button(String(localized: "Recover older iCloud edits")) {
            [weak self] in
            self?.run("import")
          }
          importBtn.isEnabled = !busy
          dynamicContainer.addArrangedSubview(importBtn)
        }

        if owner {
          let ownerNote = SettingsUI.label(
            String(
              localized:
                "Keep the original owner’s recovery key. It restores access to the library keyring."
            ),
            font: HaruTypography.supporting,
            color: HaruColors.textSecondary
          )
          dynamicContainer.addArrangedSubview(ownerNote)
          ownerNote.widthAnchor.constraint(equalTo: dynamicContainer.widthAnchor).isActive = true

          if #available(macOS 26, *) {
            incomingField.isEnabled = !busy
            dynamicContainer.addArrangedSubview(incomingField)
            incomingField.widthAnchor.constraint(equalTo: dynamicContainer.widthAnchor).isActive = true

            let authBtn = SettingsUI.button("") { [weak self] in
              self?.request("Authorize device")
            }
            dynamicContainer.addArrangedSubview(authBtn)
            authorizeButton = authBtn

            for recipient in manifest.recipients {
              let revokeBtn = SettingsUI.button(
                "Revoke " + syncSecurityFingerprint(recipient.device), style: .destructive
              ) { [weak self] in
                self?.request("Revoke device and rotate keys", removing: recipient.device)
              }
              revokeBtn.isEnabled = !busy
              dynamicContainer.addArrangedSubview(revokeBtn)
            }
          }

          let rotateBtn = SettingsUI.button(String(localized: "Rotate sync keys…")) { [weak self] in
            self?.request("Rotate sync keys")
          }
          rotateBtn.isEnabled = !busy
          dynamicContainer.addArrangedSubview(rotateBtn)

          let reencryptBtn = SettingsUI.button(
            String(localized: "Re-encrypt and verify cloud history…")
          ) { [weak self] in
            self?.request("Re-encrypt and retire old keys")
          }
          reencryptBtn.isEnabled = !busy
          dynamicContainer.addArrangedSubview(reencryptBtn)

          if manifest.policy.phase == 1 {
            let closeLegacyBtn = SettingsUI.button(
              String(localized: "Remove verified legacy records…"), style: .destructive
            ) { [weak self] in
              self?.request("Close legacy sync")
            }
            closeLegacyBtn.isEnabled = !busy
            dynamicContainer.addArrangedSubview(closeLegacyBtn)
          }
        }
      }

      if !owner {
        recoveryField.isEnabled = !busy
        dynamicContainer.addArrangedSubview(recoveryField)
        recoveryField.widthAnchor.constraint(equalTo: dynamicContainer.widthAnchor).isActive = true

        let recoverBtn = SettingsUI.button(
          String(localized: "Recover owner access"), style: .primary
        ) { [weak self] in
          self?.run("recover")
        }
        dynamicContainer.addArrangedSubview(recoverBtn)
        recoverButton = recoverBtn
      }

      if busy {
        spinner.startAnimation(nil)
      } else {
        spinner.stopAnimation(nil)
      }

      messageLabel.stringValue = message
      messageLabel.isHidden = message.isEmpty
      updateDerivedControls()
    }

    private func request(_ action: String, removing: Data? = nil) {
      self.removing = removing
      SettingsUI.confirm(
        from: self,
        title: action,
        message: syncSecurityConfirmationMessage(for: action),
        confirmTitle: action,
        destructive: action != "Authorize device"
      ) { [weak self] in
        self?.run(action)
      }
    }

    private func run(_ action: String) {
      busy = true
      message = ""
      let incomingValue = incomingField.stringValue
      let recoveryValue = recoveryField.stringValue
      let removingDevice = removing
      rebuild()
      Task { @MainActor in
        defer {
          self.busy = false
          self.recoveryField.stringValue = ""
          self.rebuild()
        }
        do {
          let zone = try await SecureZone.existing(self.kind)
          if #available(macOS 26, *) {
            self.device = try SecuritySession.device(zone.local).publicKey.rawRepresentation
              .base64EncodedString()
          }
          if action != "read" {
            guard
              try await LAContext().evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: String(localized: "Manage Haru sync security."))
            else { return }
          }
          let ownerKey =
            action == "recover"
            ? try LibraryProtection(self.kind, recovery: recoveryValue)
            : try zone.local.authority()
          if action == "recover" { try ownerKey.publish() }
          var snapshot = try await zone.load(write: action != "read", recovery: ownerKey)
          var devices = snapshot.session.manifest.recipients.map(\.device)
          switch action {
          case "recover":
            guard snapshot.session.canManage else { throw CocoaError(.fileReadNoPermission) }
            try zone.local.saveAuthority(ownerKey)
          case "import":
            try await zone.importLegacy()
          case "Authorize device":
            guard let data = Data(base64Encoded: incomingValue) else {
              throw CocoaError(.fileReadCorruptFile)
            }
            devices.append(data)
            snapshot = try await zone.update(snapshot, owner: ownerKey, devices: devices)
            self.incomingField.stringValue = ""
          case "Rotate sync keys", "Revoke device and rotate keys":
            devices.removeAll { $0 == removingDevice }
            snapshot = try await zone.update(
              snapshot, owner: ownerKey, devices: devices, rotate: true)
          case "Re-encrypt and retire old keys":
            snapshot = try await zone.rewriteAndVerify(owner: ownerKey)
          case "Close legacy sync":
            try await zone.importLegacy(removeVerified: true)
            let latest = try await zone.load()
            guard latest.session.pin.digest == snapshot.session.pin.digest else {
              throw CocoaError(.fileWriteUnknown)
            }
            snapshot = try await zone.update(latest, owner: ownerKey, devices: devices, phase: 2)
          default:
            break
          }
          self.manifest = snapshot.session.manifest
          self.owner = snapshot.session.canManage
          if action != "read" {
            self.message = String(localized: "Completed. Choose Sync Now to refresh this device.")
          }
        } catch {
          self.message = error.localizedDescription
        }
      }
    }
  }
#else
  @MainActor
  final class SyncSecurityControls: UIStackView {
    private let kind: Kind
    private var manifest: SecurityManifest?
    private var owner = false
    private var device = ""
    private var message = ""
    private var busy = false
    private var removing: Data?
    private var cancellables = Set<AnyCancellable>()
    private weak var authorizeButton: UIButton?
    private weak var recoverButton: UIButton?

    private let dynamicContainer = UIStackView()
    private let incomingField = UITextField()
    private let recoveryField = UITextField()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let messageLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.textSecondary)

    init(kind: Kind) {
      self.kind = kind
      super.init(frame: .zero)
      axis = .vertical
      alignment = .fill
      spacing = 10
      translatesAutoresizingMaskIntoConstraints = false

      incomingField.placeholder = String(localized: "Public enrollment key")
      incomingField.accessibilityLabel = String(localized: "Public enrollment key")
      incomingField.borderStyle = .roundedRect
      incomingField.autocorrectionType = .no
      incomingField.autocapitalizationType = .none
      incomingField.addTarget(self, action: #selector(fieldChanged), for: .editingChanged)

      recoveryField.placeholder = String(localized: "Original owner recovery key")
      recoveryField.accessibilityLabel = String(localized: "Original owner recovery key")
      recoveryField.borderStyle = .roundedRect
      recoveryField.isSecureTextEntry = true
      recoveryField.addTarget(self, action: #selector(fieldChanged), for: .editingChanged)

      dynamicContainer.axis = .vertical
      dynamicContainer.alignment = .fill
      dynamicContainer.spacing = 8

      spinner.hidesWhenStopped = true

      addArrangedSubview(
        SettingsSection(
          title: String(localized: "Sync security"),
          content: [dynamicContainer, spinner, messageLabel]
        ))

      NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.recoveryField.text = ""; self?.rebuild() }
        .store(in: &cancellables)

      rebuild()
    }

    required init(coder: NSCoder) { fatalError("Programmatic sync security controls") }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil {
        recoveryField.text = ""
        updateDerivedControls()
      }
    }

    @objc private func fieldChanged() {
      updateDerivedControls()
    }

    private func updateDerivedControls() {
      if let authorizeButton {
        let bytes = Data(base64Encoded: incomingField.text ?? "") ?? Data()
        let valid = bytes.isEmpty ? nil : bytes
        authorizeButton.isHidden = valid == nil
        if let valid {
          var config = authorizeButton.configuration ?? .filled()
          config.title = "Authorize " + syncSecurityFingerprint(valid)
          authorizeButton.configuration = config
        }
        authorizeButton.isEnabled = !busy && valid != nil
      }
      recoverButton?.isEnabled = !busy && !(recoveryField.text ?? "").isEmpty
    }

    private func rebuild() {
      authorizeButton = nil
      recoverButton = nil
      for view in dynamicContainer.arrangedSubviews {
        dynamicContainer.removeArrangedSubview(view)
        view.removeFromSuperview()
      }

      let checkButton = SettingsUI.button(String(localized: "Check security and device access")) {
        [weak self] in
        self?.run("read")
      }
      checkButton.isEnabled = !busy
      dynamicContainer.addArrangedSubview(checkButton)

      if !device.isEmpty, let key = Data(base64Encoded: device) {
        let fp = UILabel()
        fp.text = "This device · " + syncSecurityFingerprint(key)
        fp.font = .monospacedSystemFont(
          ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .regular)
        fp.textColor = HaruColors.textPrimary
        fp.numberOfLines = 0
        dynamicContainer.addArrangedSubview(fp)

        let copyBtn = SettingsUI.button(String(localized: "Copy public enrollment key")) {
          [weak self] in
          guard let self else { return }
          UIPasteboard.general.string = self.device
        }
        copyBtn.isEnabled = !busy
        dynamicContainer.addArrangedSubview(copyBtn)
      }

      if let manifest {
        dynamicContainer.addArrangedSubview(
          SettingsUI.label(
            String(
              localized:
                "Key generation \(manifest.policy.epoch) · Policy \(manifest.policy.generation)")))
        dynamicContainer.addArrangedSubview(
          SettingsUI.label(
            manifest.policy.epoch == 1
              ? String(
                localized:
                  "iCloud Keychain enrollment is open. The first rotation limits access to the owner and explicitly authorized devices."
              )
              : String(
                localized: "Only the owner and authorized devices can receive new sync keys."),
            font: HaruTypography.supporting,
            color: HaruColors.textSecondary
          ))

        if manifest.policy.phase < 2 {
          let importBtn = SettingsUI.button(String(localized: "Recover older iCloud edits")) {
            [weak self] in
            self?.run("import")
          }
          importBtn.isEnabled = !busy
          dynamicContainer.addArrangedSubview(importBtn)
        }

        if owner {
          dynamicContainer.addArrangedSubview(
            SettingsUI.label(
              String(
                localized:
                  "Keep the original owner’s recovery key. It restores access to the library keyring."
              ),
              font: HaruTypography.supporting,
              color: HaruColors.textSecondary
            ))

          if #available(iOS 26, *) {
            incomingField.isEnabled = !busy
            dynamicContainer.addArrangedSubview(incomingField)

            let authBtn = SettingsUI.button("") { [weak self] in
              self?.request("Authorize device")
            }
            dynamicContainer.addArrangedSubview(authBtn)
            authorizeButton = authBtn

            for recipient in manifest.recipients {
              let revokeBtn = SettingsUI.button(
                "Revoke " + syncSecurityFingerprint(recipient.device), style: .destructive
              ) { [weak self] in
                self?.request("Revoke device and rotate keys", removing: recipient.device)
              }
              revokeBtn.isEnabled = !busy
              dynamicContainer.addArrangedSubview(revokeBtn)
            }
          }

          let rotateBtn = SettingsUI.button(String(localized: "Rotate sync keys…")) { [weak self] in
            self?.request("Rotate sync keys")
          }
          rotateBtn.isEnabled = !busy
          dynamicContainer.addArrangedSubview(rotateBtn)

          let reencryptBtn = SettingsUI.button(
            String(localized: "Re-encrypt and verify cloud history…")
          ) { [weak self] in
            self?.request("Re-encrypt and retire old keys")
          }
          reencryptBtn.isEnabled = !busy
          dynamicContainer.addArrangedSubview(reencryptBtn)

          if manifest.policy.phase == 1 {
            let closeLegacyBtn = SettingsUI.button(
              String(localized: "Remove verified legacy records…"), style: .destructive
            ) { [weak self] in
              self?.request("Close legacy sync")
            }
            closeLegacyBtn.isEnabled = !busy
            dynamicContainer.addArrangedSubview(closeLegacyBtn)
          }
        }
      }

      if !owner {
        recoveryField.isEnabled = !busy
        dynamicContainer.addArrangedSubview(recoveryField)

        let recoverBtn = SettingsUI.button(
          String(localized: "Recover owner access"), style: .primary
        ) { [weak self] in
          self?.run("recover")
        }
        dynamicContainer.addArrangedSubview(recoverBtn)
        recoverButton = recoverBtn
      }

      if busy {
        spinner.startAnimating()
      } else {
        spinner.stopAnimating()
      }

      messageLabel.text = message
      messageLabel.isHidden = message.isEmpty
      updateDerivedControls()
    }

    private func request(_ action: String, removing: Data? = nil) {
      self.removing = removing
      SettingsUI.confirm(
        from: self,
        title: action,
        message: syncSecurityConfirmationMessage(for: action),
        confirmTitle: action,
        destructive: action != "Authorize device"
      ) { [weak self] in
        self?.run(action)
      }
    }

    private func run(_ action: String) {
      busy = true
      message = ""
      let incomingValue = incomingField.text ?? ""
      let recoveryValue = recoveryField.text ?? ""
      let removingDevice = removing
      rebuild()
      Task { @MainActor in
        defer {
          self.busy = false
          self.recoveryField.text = ""
          self.rebuild()
        }
        do {
          let zone = try await SecureZone.existing(self.kind)
          if #available(iOS 26, *) {
            self.device = try SecuritySession.device(zone.local).publicKey.rawRepresentation
              .base64EncodedString()
          }
          if action != "read" {
            guard
              try await LAContext().evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: String(localized: "Manage Haru sync security."))
            else { return }
          }
          let ownerKey =
            action == "recover"
            ? try LibraryProtection(self.kind, recovery: recoveryValue)
            : try zone.local.authority()
          if action == "recover" { try ownerKey.publish() }
          var snapshot = try await zone.load(write: action != "read", recovery: ownerKey)
          var devices = snapshot.session.manifest.recipients.map(\.device)
          switch action {
          case "recover":
            guard snapshot.session.canManage else { throw CocoaError(.fileReadNoPermission) }
            try zone.local.saveAuthority(ownerKey)
          case "import":
            try await zone.importLegacy()
          case "Authorize device":
            guard let data = Data(base64Encoded: incomingValue) else {
              throw CocoaError(.fileReadCorruptFile)
            }
            devices.append(data)
            snapshot = try await zone.update(snapshot, owner: ownerKey, devices: devices)
            self.incomingField.text = ""
          case "Rotate sync keys", "Revoke device and rotate keys":
            devices.removeAll { $0 == removingDevice }
            snapshot = try await zone.update(
              snapshot, owner: ownerKey, devices: devices, rotate: true)
          case "Re-encrypt and retire old keys":
            snapshot = try await zone.rewriteAndVerify(owner: ownerKey)
          case "Close legacy sync":
            try await zone.importLegacy(removeVerified: true)
            let latest = try await zone.load()
            guard latest.session.pin.digest == snapshot.session.pin.digest else {
              throw CocoaError(.fileWriteUnknown)
            }
            snapshot = try await zone.update(latest, owner: ownerKey, devices: devices, phase: 2)
          default:
            break
          }
          self.manifest = snapshot.session.manifest
          self.owner = snapshot.session.canManage
          if action != "read" {
            self.message = String(localized: "Completed. Choose Sync Now to refresh this device.")
          }
        } catch {
          self.message = error.localizedDescription
        }
      }
    }
  }
#endif
