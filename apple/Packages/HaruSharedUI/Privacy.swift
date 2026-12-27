import LocalAuthentication
import SwiftUI

@MainActor final class Privacy: ObservableObject {
  static let shared = Privacy()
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
      } catch { message = "Passphrase not accepted." }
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
      }
      locked = false
      message = nil
    } catch { if context === auth { message = error.localizedDescription } }
  }
}
struct PrivacyGate<Content: View>: View {
  @ObservedObject private var privacy = Privacy.shared
  @Environment(\.scenePhase) private var phase
  @ViewBuilder let content: () -> Content
  var body: some View {
    Group {
      if privacy.locked {
        VStack(spacing: 18) {
          Image(systemName: "lock.fill").font(.largeTitle)
          #if JOURNAL
            if privacy.verifier != nil { AlternateUnlock(create: false).frame(maxWidth: 280) }
          #endif
          Button("Unlock Journal") { Task { await privacy.authenticate() } }
          if let error = privacy.message { Text(error).font(.caption) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        content()
      }
    }
    .onChange(of: phase) {
      #if os(macOS)
        if phase == .background || (phase == .inactive && !privacy.authenticating) {
          privacy.lock()
        }
      #else
        if phase == .background { privacy.lock() }
      #endif
    }
    #if os(iOS)
      .privacySensitive(privacy.enabled)
      .overlay {
        if privacy.enabled && phase != .active {
          Color(uiColor: .systemBackground).ignoresSafeArea()
        }
      }
    #endif
  }
}
#if JOURNAL
  private struct AlternateUnlock: View {
    let create: Bool
    @ObservedObject var privacy = Privacy.shared
    @SecretState private var password = ""
    @SecretState private var confirmation = ""
    var body: some View {
      SecureField(
        create ? "Separate passphrase (12+ characters)" : "Journal passphrase", text: $password)
      if create { SecureField("Confirm passphrase", text: $confirmation) }
      Button(create ? "Set alternate passphrase" : "Use passphrase") {
        let pass = password
        password = ""
        confirmation = ""
        Task { await privacy.check(pass, create: create) }
      }.disabled(privacy.checking || password.count < 12 || (create && password != confirmation))
    }
  }
  struct JournalLockSettings: View {
    @ObservedObject var privacy = Privacy.shared
    var body: some View {
      Section("Privacy") {
        Text(
          "Require device authentication when returning to Journal on this device. This hides the interface. Ordinary entries and backups remain readable in storage."
        ).font(.caption)
        Button(privacy.enabled ? "Disable lock" : "Enable lock") {
          Task { await privacy.authenticate(toggle: true) }
        }
        if privacy.enabled {
          Button("Lock Journal") { privacy.lock() }
          Text(
            "An optional separate passphrase can also unlock this device. Device authentication remains available."
          ).font(.caption)
          if privacy.verifier == nil {
            AlternateUnlock(create: true)
          } else {
            Button("Remove alternate passphrase") { privacy.clearPassphrase() }
          }
        }
        if let message = privacy.message { Text(message).foregroundStyle(.red) }
      }
    }
  }
  struct PrivateDraft: Identifiable {
    let id = UUID()
    var encrypted: Data?
  }
  private typealias SecretState<Value> = SwiftUI.State<Value>
  struct PrivateEditor: View {
    let draft: PrivateDraft
    let insert: (Data) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @SecretState private var password = ""
    @SecretState private var repeatPassword = ""
    @SecretState private var text = ""
    @SecretState private var busy = false
    @SecretState private var message: String?
    @SecretState private var active = true
    var body: some View {
      VStack(alignment: .leading, spacing: 14) {
        Text("Private text").font(.headline)
        Text(
          "Only this attachment is encrypted. Keep your passphrase. There is no recovery. Dates and the rest of the entry remain visible."
        ).font(.caption)
        if draft.encrypted == nil || !text.isEmpty {
          TextEditor(text: $text).disabled(draft.encrypted != nil).autocorrectionDisabled().frame(
            minHeight: 130)
        }
        if draft.encrypted == nil || text.isEmpty {
          SecureField("Passphrase", text: $password)
          if draft.encrypted == nil {
            SecureField("Confirm passphrase (12+ characters)", text: $repeatPassword)
          }
          Button(draft.encrypted == nil ? "Encrypt and attach" : "Decrypt") { run() }
            .disabled(
              busy || password.isEmpty
                || (draft.encrypted == nil
                  && (text.isEmpty || password.count < 12 || password != repeatPassword))
            )
        }
        if let message { Text(message).foregroundStyle(.red) }
        Button("Close") { dismiss() }
      }.padding().frame(idealWidth: 430, idealHeight: 440).interactiveDismissDisabled()
        .onDisappear {
          active = false
          text = ""
          password = ""
          repeatPassword = ""
        }
    }
    func run() {
      busy = true
      let pass = password
      let body = text
      Task {
        defer { busy = false }
        do {
          if let data = draft.encrypted {
            let plain = try await Task.detached { try PrivateText.open(data, password: pass) }.value
            if active {
              text = plain
              password = ""
              message = nil
            }
          } else {
            let data = try await Task.detached { try PrivateText.seal(body, password: pass) }.value
            if active {
              try insert(data)
              dismiss()
            }
          }
        } catch {
          message =
            "Could not open or save private text. Check the passphrase, storage and 1 MiB limit."
        }
      }
    }
  }
#endif
