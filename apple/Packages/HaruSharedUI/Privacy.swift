import Foundation
import LocalAuthentication
import Combine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor final class Privacy: ObservableObject {
  static let shared = Privacy()
  private static let sharedLockKey = "HaruJournalLockEnabled"
  private static var sharedDefaults: UserDefaults {
    UserDefaults(suiteName: "group.haru.integration") ?? .standard
  }
  static var isJournalLockEnabled: Bool {
    #if JOURNAL
      return shared.enabled
    #else
      return sharedDefaults.bool(forKey: sharedLockKey)
    #endif
  }
  @Published private(set) var enabled = false
  @Published private(set) var locked = false
  @Published var message: String?
  private var context: LAContext?
  private let defaults: UserDefaults
  private var generation = 0
  var authenticating: Bool { context != nil }
  #if JOURNAL
    @Published private(set) var verifier: Data?
    @Published private(set) var checking = false
    func check(_ password: String, create: Bool) async {
      guard enabled, create != locked, !checking, context == nil else { return }
      let ticket = generation
      checking = true
      defer { checking = false }
      do {
        if create {
          let data = try await Task.detached {
            try PrivateText.seal("Haru Journal unlock", password: password)
          }.value
          guard generation == ticket, enabled, !locked else { return }
          verifier = data
          defaults.set(data, forKey: "JournalAlternateUnlock")
        } else if let verifier {
          let value = try await Task.detached { try PrivateText.open(verifier, password: password) }
            .value
          guard generation == ticket, locked, value == "Haru Journal unlock",
            self.verifier == verifier
          else { return }
          locked = false
        }
        message = nil
      } catch { message = String(localized: "Passphrase not accepted.") }
    }
    func clearPassphrase() {
      guard !locked else { return }
      verifier = nil
      defaults.removeObject(forKey: "JournalAlternateUnlock")
    }
  #endif
  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    #if JOURNAL
      verifier = defaults.data(forKey: "JournalAlternateUnlock")
      enabled = defaults.bool(forKey: "RequireJournalAuthentication")
      locked = enabled
      Self.sharedDefaults.set(enabled, forKey: Self.sharedLockKey)
    #endif
  }
  func lock() {
    guard enabled else { return }
    generation += 1
    context?.invalidate()
    context = nil
    locked = true
  }
  func authenticate(toggle: Bool = false) async {
    #if JOURNAL
      guard !checking else { return }
    #endif
    guard context == nil else { return }
    let auth = LAContext()
    context = auth
    defer { if context === auth { context = nil } }
    do {
      let ok = try await auth.evaluatePolicy(
        .deviceOwnerAuthentication,
        localizedReason: toggle ? "Change Journal lock settings" : "Open your journal")
      guard ok, context === auth else { return }
      if toggle {
        #if JOURNAL
          if enabled { clearPassphrase() }
        #endif
        enabled.toggle()
        defaults.set(enabled, forKey: "RequireJournalAuthentication")
        Self.sharedDefaults.set(enabled, forKey: Self.sharedLockKey)
      }
      locked = false
      message = nil
    } catch { if context === auth { message = error.localizedDescription } }
  }
}

#if os(macOS)
final class PrivacyGate: NSView, NSTextFieldDelegate {
  private let privacy = Privacy.shared
  private let lock = NSImageView()
  private let pass = NSSecureTextField()
  private lazy var unlock = NSButton(
    title: String(localized: "Unlock Journal"), target: self, action: #selector(authenticate))
  private lazy var alternate = NSButton(
    title: String(localized: "Use passphrase"), target: self, action: #selector(verify))
  private let message = NSTextField(wrappingLabelWithString: "")
  private var changes: AnyCancellable?
  override init(frame: CGRect) {
    super.init(frame: frame)
    lock.image = NSImage(
      systemSymbolName: "lock.fill", accessibilityDescription: String(localized: "Journal locked")
    )?.withSymbolConfiguration(.init(pointSize: 28, weight: .medium))
    pass.placeholderString = String(localized: "Journal passphrase")
    pass.setAccessibilityLabel(String(localized: "Journal passphrase"))
    pass.delegate = self
    pass.target = self
    pass.action = #selector(verify)
    message.textColor = HaruColors.textSecondary
    message.alignment = .center
    for view: NSView in [lock, pass, alternate, unlock, message] { addSubview(view) }
    changes = privacy.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.update() }
    update()
  }
  required init?(coder: NSCoder) { nil }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { pass.stringValue = "" }
  }
  func controlTextDidChange(_ obj: Notification) { update() }
  private func update() {
    #if JOURNAL
      pass.isHidden = privacy.verifier == nil
      alternate.isHidden = pass.isHidden
      alternate.isEnabled = !privacy.checking && pass.stringValue.count >= 12
    #else
      pass.isHidden = true
      alternate.isHidden = true
    #endif
    message.stringValue = privacy.message ?? ""
    needsLayout = true
  }
  override func layout() {
    super.layout()
    let x = bounds.midX, y = bounds.midY
    lock.frame = CGRect(x: x - 20, y: y + 80, width: 40, height: 40)
    pass.frame = CGRect(x: x - 140, y: y + 38, width: 280, height: 24)
    alternate.frame = CGRect(x: x - 110, y: y - 8, width: 220, height: 32)
    unlock.frame = CGRect(x: x - 110, y: y - 54, width: 220, height: 32)
    message.frame = CGRect(x: x - 170, y: y - 118, width: 340, height: 52)
  }
  override func draw(_ dirtyRect: NSRect) {
    HaruColors.surfaceBase.setFill()
    bounds.fill()
  }
  @objc private func authenticate() { Task { await privacy.authenticate() } }
  @objc private func verify() {
    #if JOURNAL
      let password = pass.stringValue
      guard password.count >= 12 else { return }
      pass.stringValue = ""
      Task { await privacy.check(password, create: false) }
    #endif
  }
}
#endif

#if JOURNAL
struct PrivateDraft: Identifiable {
  let id = UUID()
  var encrypted: Data?
}

private let lockDescription = String(
  localized:
    "Require device authentication when returning to Journal on this device. This hides the interface. It does not change how entries or backups are encrypted."
)
private let passDescription = String(
  localized:
    "An optional separate passphrase can also unlock this device. Device authentication remains available."
)
private let secretDescription = String(
  localized:
    "Only this attachment is encrypted. Keep your passphrase. There is no recovery. Dates and the rest of the entry remain visible."
)
private let secretFailure = String(
  localized: "Could not open or save private text. Check the passphrase, storage and 1 MiB limit.")

#if os(macOS)
final class JournalLockSettings: NSStackView, NSTextFieldDelegate {
  private let privacy = Privacy.shared
  private let pass = NSSecureTextField()
  private let repeatPass = NSSecureTextField()
  private let message = NSTextField(wrappingLabelWithString: "")
  private let details = NSTextField(wrappingLabelWithString: passDescription)
  private lazy var toggle = NSButton(
    title: String(localized: "Enable lock"), target: self, action: #selector(toggleLock))
  private lazy var lock = NSButton(
    title: String(localized: "Lock Journal"), target: self, action: #selector(lockNow))
  private lazy var action = NSButton(
    title: String(localized: "Set alternate passphrase"), target: self, action: #selector(setPassphrase))
  private var changes: AnyCancellable?
  override init(frame: NSRect) {
    super.init(frame: frame)
    orientation = .vertical
    alignment = .leading
    spacing = 10
    let title = NSTextField(labelWithString: String(localized: "Journal lock"))
    title.font = .preferredFont(forTextStyle: .headline)
    let description = NSTextField(wrappingLabelWithString: lockDescription)
    for field in [description, details] {
      field.font = HaruTypography.supporting
      field.textColor = HaruColors.textSecondary
      field.preferredMaxLayoutWidth = 430
    }
    message.textColor = HaruColors.destructive
    pass.placeholderString = String(localized: "Separate passphrase (12+ characters)")
    repeatPass.placeholderString = String(localized: "Confirm passphrase")
    pass.setAccessibilityLabel(String(localized: "Separate passphrase (12+ characters)"))
    repeatPass.setAccessibilityLabel(String(localized: "Confirm passphrase"))
    for field in [pass, repeatPass] {
      field.delegate = self
      field.widthAnchor.constraint(equalToConstant: 280).isActive = true
    }
    for view: NSView in [title, description, toggle, lock, details, pass, repeatPass, action, message] { addArrangedSubview(view) }
    changes = privacy.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.update() }
    update()
  }
  required init?(coder: NSCoder) { nil }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      pass.stringValue = ""
      repeatPass.stringValue = ""
    }
  }
  private func update() {
    toggle.title = privacy.enabled ? String(localized: "Disable lock") : String(localized: "Enable lock")
    lock.isHidden = !privacy.enabled
    action.isHidden = lock.isHidden
    details.isHidden = lock.isHidden
    pass.isHidden = !privacy.enabled || privacy.verifier != nil
    repeatPass.isHidden = pass.isHidden
    action.title = privacy.verifier == nil
      ? String(localized: "Set alternate passphrase")
      : String(localized: "Remove alternate passphrase")
    action.contentTintColor = privacy.verifier == nil ? nil : HaruColors.destructive
    action.isEnabled = !privacy.checking && (privacy.verifier != nil ||
      pass.stringValue.count >= 12 && pass.stringValue == repeatPass.stringValue)
    message.stringValue = privacy.message ?? ""
    message.isHidden = message.stringValue.isEmpty
  }
  func controlTextDidChange(_ notification: Notification) { update() }
  @objc private func lockNow() { privacy.lock() }
  @objc private func toggleLock() { Task { await privacy.authenticate(toggle: true) } }
  @objc private func setPassphrase() {
    if privacy.verifier != nil { privacy.clearPassphrase(); return }
    let password = pass.stringValue
    guard password.count >= 12, password == repeatPass.stringValue else { return }
    pass.stringValue = ""
    repeatPass.stringValue = ""
    Task { await privacy.check(password, create: true) }
  }
}

final class PrivateEditor: NSViewController, NSTextFieldDelegate, NSTextViewDelegate {
  private let draft: PrivateDraft
  private let insert: (Data) throws -> Void
  private let pass = NSSecureTextField()
  private let confirmation = NSSecureTextField()
  private let body = NSTextView()
  private let scroll = NSScrollView()
  private let message = NSTextField(wrappingLabelWithString: "")
  private lazy var action = NSButton(
    title: draft.encrypted == nil
      ? String(localized: "Encrypt and attach") : String(localized: "Decrypt"),
    target: self, action: #selector(run))
  private var busy = false
  private var revealed = false
  init(draft: PrivateDraft, insert: @escaping (Data) throws -> Void) {
    self.draft = draft
    self.insert = insert
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { nil }
  override func loadView() {
    view = DesktopSurface(HaruColors.surfaceBase)
    preferredContentSize = CGSize(width: 430, height: 440)
    view.frame.size = preferredContentSize
    let title = view.addDesktopLabel(String(localized: "Private text"), size: 15, weight: .semibold)
    title.frame = CGRect(x: 18, y: 16, width: 394, height: 22)
    let caption = NSTextField(wrappingLabelWithString: secretDescription)
    caption.font = .preferredFont(forTextStyle: .caption1)
    caption.frame = CGRect(x: 18, y: 42, width: 394, height: 44)
    scroll.frame = CGRect(x: 18, y: 88, width: 394, height: 130)
    scroll.hasVerticalScroller = true
    scroll.borderType = .bezelBorder
    body.frame = scroll.contentView.bounds
    body.autoresizingMask = .width
    body.textContainer?.widthTracksTextView = true
    body.isEditable = draft.encrypted == nil
    body.isRichText = false
    body.font = .preferredFont(forTextStyle: .body)
    body.setAccessibilityLabel(String(localized: "Secret note"))
    body.isAutomaticSpellingCorrectionEnabled = false
    body.isContinuousSpellCheckingEnabled = false
    body.delegate = self
    scroll.documentView = body
    pass.placeholderString = String(localized: "Passphrase")
    confirmation.placeholderString = String(localized: "Confirm passphrase (12+ characters)")
    pass.setAccessibilityLabel(String(localized: "Passphrase"))
    confirmation.setAccessibilityLabel(String(localized: "Confirm passphrase (12+ characters)"))
    pass.delegate = self
    confirmation.delegate = self
    confirmation.frame = CGRect(x: 18, y: 270, width: 394, height: 24)
    message.textColor = HaruColors.validationError
    message.frame = CGRect(x: 18, y: 344, width: 394, height: 40)
    let close = NSButton(title: String(localized: "Close"), target: self, action: #selector(finish))
    close.frame = CGRect(x: 12, y: 390, width: 94, height: 32)
    for subview: NSView in [caption, scroll, pass, confirmation, action, message, close] { view.addSubview(subview) }
    update()
  }
  func controlTextDidChange(_ notification: Notification) { update() }
  func textDidChange(_ notification: Notification) { update() }
  private func update() {
    let create = draft.encrypted == nil
    scroll.isHidden = !create && !revealed
    pass.isHidden = revealed
    action.isHidden = revealed
    confirmation.isHidden = !create
    pass.frame = CGRect(x: 18, y: create ? 232 : 90, width: 394, height: 24)
    action.frame = CGRect(x: 12, y: create ? 304 : 126, width: 178, height: 32)
    action.isEnabled = !busy && !pass.stringValue.isEmpty && (!create ||
      (!body.string.isEmpty && pass.stringValue.count >= 12 && pass.stringValue == confirmation.stringValue))
  }
  @objc private func finish() {
    if let window = view.window, let parent = window.sheetParent { parent.endSheet(window) }
    else { dismiss(nil) }
  }
  override func viewDidDisappear() {
    super.viewDidDisappear()
    body.string = ""
    pass.stringValue = ""
    confirmation.stringValue = ""
  }
  @objc private func run() {
    guard action.isEnabled else { return }
    busy = true
    update()
    let password = pass.stringValue, text = body.string
    Task {
      defer { busy = false; update() }
      do {
        if let data = draft.encrypted {
          let plain = try await Task.detached { try PrivateText.open(data, password: password) }.value
          guard view.window != nil, !Privacy.shared.locked else { return }
          body.string = plain
          pass.stringValue = ""
          message.stringValue = ""
          revealed = true
        } else {
          let data = try await Task.detached { try PrivateText.seal(text, password: password) }.value
          guard view.window != nil, !Privacy.shared.locked else { return }
          try insert(data)
          finish()
        }
      } catch { message.stringValue = secretFailure }
    }
  }
}
#else
final class JournalLockSettings: UIStackView {
  private let privacy = Privacy.shared
  private let pass = UITextField()
  private let confirm = UITextField()
  private let toggle = UIButton(type: .system)
  private let lock = UIButton(type: .system)
  private let action = UIButton(type: .system)
  private let details = UILabel()
  private let message = UILabel()
  private var changes: AnyCancellable?
  override init(frame: CGRect) {
    super.init(frame: frame)
    axis = .vertical
    spacing = 12
    let title = UILabel()
    title.text = String(localized: "Journal lock")
    title.font = .preferredFont(forTextStyle: .headline)
    let description = UILabel()
    description.text = lockDescription
    details.text = passDescription
    for label in [description, details, message] {
      label.numberOfLines = 0
      label.font = .preferredFont(forTextStyle: .subheadline)
      label.textColor = HaruColors.textSecondary
    }
    message.textColor = HaruColors.destructive
    pass.placeholder = String(localized: "Separate passphrase (12+ characters)")
    confirm.placeholder = String(localized: "Confirm passphrase")
    pass.accessibilityLabel = String(localized: "Separate passphrase (12+ characters)")
    confirm.accessibilityLabel = String(localized: "Confirm passphrase")
    for field in [pass, confirm] {
      field.isSecureTextEntry = true
      field.borderStyle = .roundedRect
      field.addTarget(self, action: #selector(update), for: .editingChanged)
    }
    toggle.addAction(UIAction { _ in Task { await Privacy.shared.authenticate(toggle: true) } }, for: .touchUpInside)
    lock.setTitle(String(localized: "Lock Journal"), for: .normal)
    lock.addAction(UIAction { _ in Privacy.shared.lock() }, for: .touchUpInside)
    action.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      if self.privacy.verifier != nil { self.privacy.clearPassphrase(); return }
      let password = self.pass.text ?? ""
      self.pass.text = ""
      self.confirm.text = ""
      Task { await Privacy.shared.check(password, create: true) }
    }, for: .touchUpInside)
    for view: UIView in [title, description, toggle, lock, details, pass, confirm, action, message] { addArrangedSubview(view) }
    changes = privacy.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.update() }
    update()
  }
  required init(coder: NSCoder) { fatalError("Programmatic journal lock") }
  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil {
      pass.text = ""
      confirm.text = ""
    }
  }
  @objc private func update() {
    toggle.setTitle(
      privacy.enabled ? String(localized: "Disable lock") : String(localized: "Enable lock"),
      for: .normal)
    lock.isHidden = !privacy.enabled
    action.isHidden = lock.isHidden
    details.isHidden = lock.isHidden
    pass.isHidden = !privacy.enabled || privacy.verifier != nil
    confirm.isHidden = pass.isHidden
    action.setTitle(
      privacy.verifier == nil
        ? String(localized: "Set alternate passphrase")
        : String(localized: "Remove alternate passphrase"),
      for: .normal)
    action.tintColor = privacy.verifier == nil ? Kind.journal.tint : HaruColors.destructive
    action.isEnabled = !privacy.checking && (privacy.verifier != nil ||
      (pass.text ?? "").count >= 12 && pass.text == confirm.text)
    message.text = privacy.message
    message.isHidden = privacy.message == nil
  }
}

final class PrivateEditor: UIViewController, UITextViewDelegate {
  private let draft: PrivateDraft
  private let insert: (Data) throws -> Void
  private let pass = UITextField()
  private let confirm = UITextField()
  private let body = UITextView()
  private let message = UILabel()
  private let action = UIButton(type: .system)
  private var busy = false
  private var revealed = false
  init(draft: PrivateDraft, insert: @escaping (Data) throws -> Void) {
    self.draft = draft
    self.insert = insert
    super.init(nibName: nil, bundle: nil)
    isModalInPresentation = true
  }
  required init?(coder: NSCoder) { nil }
  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = HaruColors.surfaceBase
    let scroll = UIScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    let title = UILabel()
    title.text = String(localized: "Private text")
    title.font = .preferredFont(forTextStyle: .headline)
    let caption = UILabel()
    caption.text = secretDescription
    caption.font = .preferredFont(forTextStyle: .caption1)
    caption.numberOfLines = 0
    body.font = .preferredFont(forTextStyle: .body)
    body.backgroundColor = HaruColors.surfaceSidebar
    body.layer.cornerRadius = 8
    body.isEditable = draft.encrypted == nil
    body.accessibilityLabel = String(localized: "Secret note")
    body.delegate = self
    body.autocorrectionType = .no
    body.spellCheckingType = .no
    pass.placeholder = String(localized: "Passphrase")
    confirm.placeholder = String(localized: "Confirm passphrase (12+ characters)")
    pass.accessibilityLabel = String(localized: "Passphrase")
    confirm.accessibilityLabel = String(localized: "Confirm passphrase (12+ characters)")
    for field in [pass, confirm] {
      field.borderStyle = .roundedRect
      field.isSecureTextEntry = true
      field.addTarget(self, action: #selector(update), for: .editingChanged)
    }
    message.textColor = HaruColors.validationError
    message.numberOfLines = 0
    action.setTitle(
      draft.encrypted == nil
        ? String(localized: "Encrypt and attach") : String(localized: "Decrypt"), for: .normal)
    action.addTarget(self, action: #selector(run), for: .touchUpInside)
    let close = UIButton(
      type: .system,
      primaryAction: UIAction(title: String(localized: "Close")) { [weak self] _ in
        self?.dismiss(animated: true)
      })
    let stack = UIStackView(arrangedSubviews: [title, caption, body, pass, confirm, action, message, close])
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.axis = .vertical
    stack.spacing = 14
    scroll.addSubview(stack)
    let height = body.heightAnchor.constraint(equalToConstant: 150)
    height.priority = .defaultHigh
    NSLayoutConstraint.activate([height,
      scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
      stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
      stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
      stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)])
    update()
  }
  func textViewDidChange(_ textView: UITextView) { update() }
  @objc private func update() {
    let create = draft.encrypted == nil
    body.isHidden = !create && !revealed
    pass.isHidden = revealed
    action.isHidden = revealed
    confirm.isHidden = !create
    let password = pass.text ?? ""
    action.isEnabled = !busy && !password.isEmpty && (!create ||
      (!body.text.isEmpty && password.count >= 12 && password == confirm.text))
  }
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    body.text = ""
    pass.text = ""
    confirm.text = ""
  }
  @objc private func run() {
    guard action.isEnabled else { return }
    busy = true
    update()
    let password = pass.text ?? "", text = body.text ?? ""
    Task {
      defer { busy = false; update() }
      do {
        if let data = draft.encrypted {
          let plain = try await Task.detached { try PrivateText.open(data, password: password) }.value
          guard view.window != nil, !Privacy.shared.locked else { return }
          body.text = plain
          pass.text = ""
          message.text = nil
          revealed = true
        } else {
          let data = try await Task.detached { try PrivateText.seal(text, password: password) }.value
          guard view.window != nil, !Privacy.shared.locked else { return }
          try insert(data)
          dismiss(animated: true)
        }
      } catch { message.text = secretFailure }
    }
  }
}
#endif
#endif
