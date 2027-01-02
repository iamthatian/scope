import Combine
import Foundation
import LocalAuthentication

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  @MainActor
  final class ProtectionControls<Record: Entity>: NSStackView, NSTextFieldDelegate {
    private let library: Library<Record>
    private var revealed = ""
    private var available = false
    private var entering = false
    private var message: String?
    private var authentication: LAContext?
    private var autoHideTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    private let statusRow = NSStackView()
    private let statusLabel = SettingsUI.label("", font: HaruTypography.input, color: HaruColors.textPrimary)
    private let guidanceLabel = SettingsUI.label(
      String(
        localized:
          "Save this device’s recovery key in a password manager. Keep it separate from encrypted backups."
      ),
      font: HaruTypography.supporting,
      color: HaruColors.textSecondary
    )
    private lazy var showKeyButton = SettingsUI.button(String(localized: "Show recovery key…")) {
      [weak self] in
      self?.reveal()
    }
    private let revealedLabel = SettingsUI.label(
      "", font: .monospacedSystemFont(ofSize: 11.5, weight: .regular),
      color: HaruColors.textPrimary, wrapping: true, selectable: true)
    private lazy var hideKeyButton = SettingsUI.button(String(localized: "Hide recovery key")) {
      [weak self] in
      self?.setRevealed("")
    }

    private let inputField = NSSecureTextField()
    private lazy var submitKeyButton = SettingsUI.button("", style: .primary) { [weak self] in
      self?.submitKey()
    }
    private lazy var cancelEnterButton = SettingsUI.button(String(localized: "Cancel")) {
      [weak self] in
      self?.inputField.stringValue = ""
      self?.entering = false
      self?.refreshUI()
    }
    private lazy var enterAnotherButton = SettingsUI.button(
      String(localized: "Enter another device’s key…")
    ) { [weak self] in
      self?.entering = true
      self?.refreshUI()
    }
    private let messageLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.textSecondary)

    init(library: Library<Record>) {
      self.library = library
      super.init(frame: .zero)
      orientation = .vertical
      alignment = .leading
      spacing = 14
      translatesAutoresizingMaskIntoConstraints = false

      let lockIcon = NSImageView()
      lockIcon.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)
      lockIcon.contentTintColor = HaruColors.textPrimary
      statusRow.orientation = .horizontal
      statusRow.alignment = .centerY
      statusRow.spacing = 6
      statusRow.addArrangedSubview(lockIcon)
      statusRow.addArrangedSubview(statusLabel)

      inputField.placeholderString = String(localized: "Recovery key")
      inputField.setAccessibilityLabel(String(localized: "Recovery key"))
      inputField.delegate = self
      inputField.translatesAutoresizingMaskIntoConstraints = false

      let views: [NSView] = [
        statusRow, guidanceLabel, showKeyButton, revealedLabel, hideKeyButton,
        inputField, submitKeyButton, cancelEnterButton, enterAnotherButton, messageLabel,
      ]
      for view in views {
        addArrangedSubview(view)
      }
      for fullWidth: NSView in [guidanceLabel, revealedLabel, inputField, messageLabel] {
        fullWidth.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      }

      NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
          guard let self else { return }
          if self.authentication == nil {
            self.clear()
          } else {
            self.setRevealed("")
          }
        }
        .store(in: &cancellables)

      library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.refreshUI()
      }.store(in: &cancellables)

      do {
        available = try LibraryProtection.current(library.kind) != nil
      } catch {
        message = error.localizedDescription
      }
      refreshUI()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window == nil { clear() }
    }

    func controlTextDidChange(_ obj: Notification) {
      refreshUI()
    }

    private func setRevealed(_ value: String) {
      revealed = value
      autoHideTask?.cancel()
      autoHideTask = nil
      if !value.isEmpty {
        autoHideTask = Task { [weak self] in
          try? await Task.sleep(for: .seconds(60))
          if !Task.isCancelled {
            self?.revealed = ""
            self?.refreshUI()
          }
        }
      }
      refreshUI()
    }

    private func refreshUI() {
      let busy = authentication != nil
      statusRow.isHidden = !available
      guidanceLabel.isHidden = !available
      statusLabel.stringValue =
        library.ready
        ? String(localized: "Encrypted on this device")
        : String(localized: "Key saved on this device")

      let showingKey = available && !revealed.isEmpty
      showKeyButton.isHidden = !available || showingKey
      revealedLabel.isHidden = !showingKey
      revealedLabel.stringValue = revealed
      hideKeyButton.isHidden = !showingKey

      let showEntry = entering || !available
      inputField.isHidden = !showEntry
      submitKeyButton.isHidden = !showEntry
      submitKeyButton.title =
        available
        ? String(localized: "Add sync key from another device")
        : String(localized: "Restore local key")
      cancelEnterButton.isHidden = !(showEntry && available)
      enterAnotherButton.isHidden = showEntry

      showKeyButton.isEnabled = !busy
      hideKeyButton.isEnabled = !busy
      inputField.isEnabled = !busy
      submitKeyButton.isEnabled = !busy && !inputField.stringValue.isEmpty
      cancelEnterButton.isEnabled = !busy
      enterAnotherButton.isEnabled = !busy

      messageLabel.stringValue = message ?? ""
      messageLabel.isHidden = (message ?? "").isEmpty
    }

    private func clear() {
      autoHideTask?.cancel()
      autoHideTask = nil
      authentication?.invalidate()
      authentication = nil
      revealed = ""
      inputField.stringValue = ""
      refreshUI()
    }

    private func reveal() {
      authenticate(String(localized: "Show the Haru recovery key for this device.")) {
        self.setRevealed(try LibraryProtection.current(self.library.kind)?.recovery ?? "")
      }
    }

    private func submitKey() {
      let raw = inputField.stringValue
      authenticate(String(localized: "Use a recovery key for this library.")) {
        let key = try LibraryProtection(self.library.kind, recovery: raw)
        if self.available {
          try key.publish()
          self.message = String(localized: "Sync key added. Retry sync.")
        } else {
          try key.restore()
          self.available = true
          self.message = String(localized: "Key restored. Reopen the app.")
        }
        self.inputField.stringValue = ""
        self.entering = false
        self.refreshUI()
      }
    }

    private func authenticate(_ reason: String, perform: @escaping @MainActor () throws -> Void) {
      let context = LAContext()
      authentication = context
      message = nil
      refreshUI()
      Task { @MainActor in
        defer {
          if self.authentication === context {
            self.authentication = nil
            self.refreshUI()
          }
        }
        do {
          guard
            try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason),
            self.authentication === context
          else { return }
          try perform()
        } catch {
          self.message = error.localizedDescription
          self.refreshUI()
        }
      }
    }
  }
#else
  @MainActor
  final class ProtectionControls<Record: Entity>: UIStackView {
    private let library: Library<Record>
    private var revealed = ""
    private var available = false
    private var entering = false
    private var message: String?
    private var authentication: LAContext?
    private var autoHideTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    private let statusRow = UIStackView()
    private let statusLabel = SettingsUI.label("", font: HaruTypography.input, color: HaruColors.textPrimary)
    private let guidanceLabel = SettingsUI.label(
      String(
        localized:
          "Save this device’s recovery key in a password manager. Keep it separate from encrypted backups."
      ),
      font: HaruTypography.supporting,
      color: HaruColors.textSecondary
    )
    private lazy var showKeyButton = SettingsUI.button(String(localized: "Show recovery key…")) {
      [weak self] in
      self?.reveal()
    }
    private let revealedLabel: UILabel = {
      let label = UILabel()
      label.font = .monospacedSystemFont(
        ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .regular)
      label.textColor = HaruColors.textPrimary
      label.numberOfLines = 0
      label.translatesAutoresizingMaskIntoConstraints = false
      return label
    }()
    private lazy var hideKeyButton = SettingsUI.button(String(localized: "Hide recovery key")) {
      [weak self] in
      self?.setRevealed("")
    }

    private let inputField = UITextField()
    private lazy var submitKeyButton = SettingsUI.button("", style: .primary) { [weak self] in
      self?.submitKey()
    }
    private lazy var cancelEnterButton = SettingsUI.button(String(localized: "Cancel")) {
      [weak self] in
      self?.inputField.text = ""
      self?.entering = false
      self?.refreshUI()
    }
    private lazy var enterAnotherButton = SettingsUI.button(
      String(localized: "Enter another device’s key…")
    ) { [weak self] in
      self?.entering = true
      self?.refreshUI()
    }
    private let messageLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.textSecondary)

    init(library: Library<Record>) {
      self.library = library
      super.init(frame: .zero)
      axis = .vertical
      alignment = .fill
      spacing = 14
      translatesAutoresizingMaskIntoConstraints = false

      let lockIcon = UIImageView(image: UIImage(systemName: "lock.fill"))
      lockIcon.tintColor = HaruColors.textPrimary
      lockIcon.setContentHuggingPriority(.required, for: .horizontal)
      statusRow.axis = .horizontal
      statusRow.alignment = .center
      statusRow.spacing = 8
      statusRow.addArrangedSubview(lockIcon)
      statusRow.addArrangedSubview(statusLabel)

      inputField.placeholder = String(localized: "Recovery key")
      inputField.accessibilityLabel = String(localized: "Recovery key")
      inputField.isSecureTextEntry = true
      inputField.borderStyle = .roundedRect
      inputField.addTarget(self, action: #selector(inputChanged), for: .editingChanged)

      let views: [UIView] = [
        statusRow, guidanceLabel, showKeyButton, revealedLabel, hideKeyButton,
        inputField, submitKeyButton, cancelEnterButton, enterAnotherButton, messageLabel,
      ]
      for view in views {
        addArrangedSubview(view)
      }

      NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.clear() }
        .store(in: &cancellables)

      NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
          guard let self else { return }
          if self.authentication == nil {
            self.clear()
          } else {
            self.setRevealed("")
          }
        }
        .store(in: &cancellables)

      library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.refreshUI()
      }.store(in: &cancellables)

      do {
        available = try LibraryProtection.current(library.kind) != nil
      } catch {
        message = error.localizedDescription
      }
      refreshUI()
    }

    required init(coder: NSCoder) { fatalError("Programmatic protection controls") }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil { clear() }
    }

    @objc private func inputChanged() {
      refreshUI()
    }

    private func setRevealed(_ value: String) {
      revealed = value
      autoHideTask?.cancel()
      autoHideTask = nil
      if !value.isEmpty {
        autoHideTask = Task { [weak self] in
          try? await Task.sleep(for: .seconds(60))
          if !Task.isCancelled {
            self?.revealed = ""
            self?.refreshUI()
          }
        }
      }
      refreshUI()
    }

    private func refreshUI() {
      let busy = authentication != nil
      statusRow.isHidden = !available
      guidanceLabel.isHidden = !available
      statusLabel.text =
        library.ready
        ? String(localized: "Encrypted on this device")
        : String(localized: "Key saved on this device")

      let showingKey = available && !revealed.isEmpty
      showKeyButton.isHidden = !available || showingKey
      revealedLabel.isHidden = !showingKey
      revealedLabel.text = revealed
      hideKeyButton.isHidden = !showingKey

      let showEntry = entering || !available
      inputField.isHidden = !showEntry
      submitKeyButton.isHidden = !showEntry
      var config = submitKeyButton.configuration ?? .filled()
      config.title =
        available
        ? String(localized: "Add sync key from another device")
        : String(localized: "Restore local key")
      submitKeyButton.configuration = config
      cancelEnterButton.isHidden = !(showEntry && available)
      enterAnotherButton.isHidden = showEntry

      showKeyButton.isEnabled = !busy
      hideKeyButton.isEnabled = !busy
      inputField.isEnabled = !busy
      submitKeyButton.isEnabled = !busy && !(inputField.text ?? "").isEmpty
      cancelEnterButton.isEnabled = !busy
      enterAnotherButton.isEnabled = !busy

      messageLabel.text = message
      messageLabel.isHidden = (message ?? "").isEmpty
    }

    private func clear() {
      autoHideTask?.cancel()
      autoHideTask = nil
      authentication?.invalidate()
      authentication = nil
      revealed = ""
      inputField.text = ""
      refreshUI()
    }

    private func reveal() {
      authenticate(String(localized: "Show the Haru recovery key for this device.")) {
        self.setRevealed(try LibraryProtection.current(self.library.kind)?.recovery ?? "")
      }
    }

    private func submitKey() {
      let raw = inputField.text ?? ""
      authenticate(String(localized: "Use a recovery key for this library.")) {
        let key = try LibraryProtection(self.library.kind, recovery: raw)
        if self.available {
          try key.publish()
          self.message = String(localized: "Sync key added. Retry sync.")
        } else {
          try key.restore()
          self.available = true
          self.message = String(localized: "Key restored. Reopen the app.")
        }
        self.inputField.text = ""
        self.entering = false
        self.refreshUI()
      }
    }

    private func authenticate(_ reason: String, perform: @escaping @MainActor () throws -> Void) {
      let context = LAContext()
      authentication = context
      message = nil
      refreshUI()
      Task { @MainActor in
        defer {
          if self.authentication === context {
            self.authentication = nil
            self.refreshUI()
          }
        }
        do {
          guard
            try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason),
            self.authentication === context
          else { return }
          try perform()
        } catch {
          self.message = error.localizedDescription
          self.refreshUI()
        }
      }
    }
  }
#endif
