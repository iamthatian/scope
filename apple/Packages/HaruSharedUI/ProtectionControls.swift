import LocalAuthentication
import SwiftUI

private final class ProtectionState: ObservableObject {
  @Published var revealed = ""
  @Published var input = ""
  @Published var message: String?
  @Published var available = false
  @Published var entering = false
  @Published var authentication: LAContext?
}

struct ProtectionControls<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  @StateObject private var state = ProtectionState()
  @Environment(\.scenePhase) private var phase

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if state.available {
        Label(
          library.ready ? "Encrypted on this device" : "Key saved on this device",
          systemImage: "lock.fill")
        Text(
          "Save this device’s recovery key in a password manager. Keep it separate from encrypted backups."
        )
        .font(HaruTypography.supporting)
        if state.revealed.isEmpty {
          HaruButton("Show recovery key…") { reveal() }
        } else {
          Text(state.revealed).font(HaruTypography.supporting.monospaced())
            .textSelection(.enabled).privacySensitive()
          HaruButton("Hide recovery key") { state.revealed = "" }
        }
      }
      if state.entering || !state.available {
        HaruSecureField(title: "Recovery key", text: $state.input, variant: .form)
        HaruButton(state.available ? "Add sync key from another device" : "Restore local key") {
          authenticate("Use a recovery key for this library.") {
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
          }
        }.disabled(state.input.isEmpty)
        if state.available {
          HaruButton("Cancel") {
            state.input = ""
            state.entering = false
          }
        }
      } else {
        HaruButton("Enter another device’s key…") { state.entering = true }
      }
      if let message = state.message { Text(message).font(HaruTypography.supporting) }
    }.disabled(state.authentication != nil).onAppear {
      do { state.available = try LibraryProtection.current(library.kind) != nil } catch {
        state.message = error.localizedDescription
      }
    }.onDisappear { clear() }
      .onChange(of: phase) {
        if phase == .background || (phase == .inactive && state.authentication == nil) {
          clear()
        } else if phase == .inactive {
          state.revealed = ""
        }
      }
      .task(id: state.revealed.isEmpty) {
        guard !state.revealed.isEmpty else { return }
        try? await Task.sleep(for: .seconds(60))
        if !Task.isCancelled { state.revealed = "" }
      }
  }

  private func clear() {
    state.authentication?.invalidate()
    state.authentication = nil
    state.revealed = ""
    state.input = ""
  }
  private func reveal() {
    authenticate("Show the Haru recovery key for this device.") {
      state.revealed = try LibraryProtection.current(library.kind)?.recovery ?? ""
    }
  }

  private func authenticate(_ reason: String, perform: @escaping @MainActor () throws -> Void) {
    let context = LAContext()
    state.authentication = context
    state.message = nil
    Task { @MainActor in
      defer { if state.authentication === context { state.authentication = nil } }
      do {
        guard
          try await context.evaluatePolicy(
            .deviceOwnerAuthentication,
            localizedReason: reason), state.authentication === context
        else { return }
        try perform()
      } catch { state.message = error.localizedDescription }
    }
  }
}
