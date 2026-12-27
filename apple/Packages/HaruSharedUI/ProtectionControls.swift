import LocalAuthentication
import SwiftUI

private final class ProtectionState: ObservableObject {
  @Published var revealed = ""
  @Published var input = ""
  @Published var message: String?
  @Published var available = false
  @Published var entering = false
}

struct ProtectionControls<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  @StateObject private var state = ProtectionState()
  @Environment(\.scenePhase) private var phase

  var body: some View {
    Section("Library encryption") {
      if state.available {
        Label(library.ready ? "Encrypted on this device" : "Key saved on this device",
              systemImage: "lock.fill")
        Text("Save this device’s recovery key in a password manager. The initial sync key uses iCloud Keychain. Keep encrypted backups and their recovery key separately. JSON exports are readable.")
          .font(.caption)
        if state.revealed.isEmpty {
          Button("Show recovery key…") { reveal() }
        } else {
          Text(state.revealed).font(.system(.caption, design: .monospaced))
            .textSelection(.enabled).privacySensitive()
          Button("Hide recovery key") { state.revealed = "" }
        }
      }
      if state.entering || !state.available {
        SecureField("Recovery key", text: $state.input)
        Button(state.available ? "Add sync key from another device" : "Restore local key") {
          do {
            let key = try LibraryProtection(library.kind, recovery: state.input)
            if state.available {
              try key.publish()
              state.message = "Sync key added. Retry sync."
            } else {
              try key.restore()
              state.available = true
              state.message = "Key restored. Reopen the app."
            }
            state.input = ""
            state.entering = false
          } catch { state.message = error.localizedDescription }
        }.disabled(state.input.isEmpty)
        if state.available {
          Button("Cancel") { state.input = ""; state.entering = false }
        }
      } else {
        Button("Enter another device’s key…") { state.entering = true }
      }
      if let message = state.message { Text(message).font(.caption) }
    }.onAppear {
      do { state.available = try LibraryProtection.current(library.kind) != nil }
      catch { state.message = error.localizedDescription }
    }.onDisappear { clear() }
      .onChange(of: phase) { if phase != .active { clear() } }
      .task(id: state.revealed.isEmpty) {
        guard !state.revealed.isEmpty else { return }
        try? await Task.sleep(for: .seconds(60))
        if !Task.isCancelled { state.revealed = "" }
      }
  }

  private func clear() { state.revealed = ""; state.input = "" }
  private func reveal() {
    Task {
      do {
        guard try await LAContext().evaluatePolicy(.deviceOwnerAuthentication,
          localizedReason: "Show the Haru recovery key for this device.") else { return }
        state.revealed = try LibraryProtection.current(library.kind)?.recovery ?? ""
      } catch { state.message = error.localizedDescription }
    }
  }
}
