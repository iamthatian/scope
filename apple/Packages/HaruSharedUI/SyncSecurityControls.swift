import CryptoKit
import LocalAuthentication
import SwiftUI

private final class SyncSecurityState: ObservableObject {
  @Published var manifest: SecurityManifest?
  @Published var owner = false
  @Published var device = ""
  @Published var incoming = ""
  @Published var recovery = ""
  @Published var message = ""
  @Published var busy = false
  @Published var confirm = false
  var action = ""
  var removing: Data?
}

struct SyncSecurityControls: View {
  let kind: Kind
  @StateObject private var state = SyncSecurityState()
  @Environment(\.scenePhase) private var phase
  private func request(_ action: String, removing: Data? = nil) {
    state.action = action
    state.removing = removing
    state.confirm = true
  }
  private func fingerprint(_ key: Data) -> String {
    SHA256.hash(data: key).prefix(10).map { String(format: "%02X", $0) }.joined()
  }
  var body: some View {
    DisclosureGroup("Sync security") {
      Button("Check security and device access") { run("read") }
      if !state.device.isEmpty, let key = Data(base64Encoded: state.device) {
        Text("This device · " + fingerprint(key)).font(.caption.monospaced())
        Button("Copy public enrollment key") {
          #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(state.device, forType: .string)
          #else
            UIPasteboard.general.string = state.device
          #endif
        }
      }
      if let manifest = state.manifest {
        Text("Key generation \(manifest.policy.epoch) · Policy \(manifest.policy.generation)")
        Text(
          manifest.policy.epoch == 1
            ? "iCloud Keychain enrollment is open. The first rotation limits access to the owner and explicitly authorized devices."
            : "Only the owner and authorized devices can receive new sync keys."
        )
        .font(.caption)
        if manifest.policy.phase < 2 {
          Button("Recover older iCloud edits") { run("import") }
        }
        if state.owner {
          Text("Keep the original owner’s recovery key. It restores access to the library keyring.")
            .font(.caption)
          if #available(iOS 26, macOS 26, *) {
            TextField("Public enrollment key", text: $state.incoming)
            if let bytes = Data(base64Encoded: state.incoming), !bytes.isEmpty {
              Button("Authorize " + fingerprint(bytes)) { request("Authorize device") }
            }
            ForEach(manifest.recipients, id: \.device) { recipient in
              Button("Revoke " + fingerprint(recipient.device), role: .destructive) {
                request("Revoke device and rotate keys", removing: recipient.device)
              }
            }
          }
          Button("Rotate sync keys…") { request("Rotate sync keys") }
          Button("Re-encrypt and verify cloud history…") {
            request("Re-encrypt and retire old keys")
          }
          if manifest.policy.phase == 1 {
            Button("Remove verified legacy records…", role: .destructive) {
              request("Close legacy sync")
            }
          }
        }
      }
      if !state.owner {
        SecureField("Original owner recovery key", text: $state.recovery)
        Button("Recover owner access") { run("recover") }.disabled(state.recovery.isEmpty)
      }
      if state.busy { ProgressView() }
      if !state.message.isEmpty { Text(state.message).font(.caption) }
    }
    .disabled(state.busy)
    .onDisappear { state.recovery = "" }
    .onChange(of: phase) { if phase != .active { state.recovery = "" } }
    .confirmationDialog(state.action, isPresented: $state.confirm, titleVisibility: .visible) {
      Button(state.action, role: state.action == "Authorize device" ? nil : .destructive) {
        run(state.action)
      }
    } message: {
      Text(
        state.action == "Authorize device"
          ? "Compare the fingerprint on the other device before granting access to history."
          : state.action == "Close legacy sync"
            ? "Make an encrypted backup and update every device first. Verified legacy records will be deleted. Later edits from old versions will not sync."
            : "Save your recovery key and authorize all remaining devices first. Devices without access keep local data but cannot sync."
      )
    }
  }

  private func run(_ action: String) {
    state.busy = true
    state.message = ""
    Task {
      defer {
        state.busy = false
        state.recovery = ""
      }
      do {
        let zone = try await SecureZone.existing(kind)
        if #available(iOS 26, macOS 26, *) {
          state.device = try SecuritySession.device(zone.local).publicKey.rawRepresentation
            .base64EncodedString()
        }
        if action != "read" {
          guard
            try await LAContext().evaluatePolicy(
              .deviceOwnerAuthentication,
              localizedReason: "Manage Haru sync security.")
          else { return }
        }
        let owner =
          action == "recover"
          ? try LibraryProtection(kind, recovery: state.recovery) : try zone.local.authority()
        if action == "recover" { try owner.publish() }
        var snapshot = try await zone.load(write: action != "read", recovery: owner)
        var devices = snapshot.session.manifest.recipients.map(\.device)
        switch action {
        case "recover":
          guard snapshot.session.canManage else { throw CocoaError(.fileReadNoPermission) }
          try zone.local.saveAuthority(owner)
        case "import": try await zone.importLegacy()
        case "Authorize device":
          guard let data = Data(base64Encoded: state.incoming) else {
            throw CocoaError(.fileReadCorruptFile)
          }
          devices.append(data)
          snapshot = try await zone.update(snapshot, owner: owner, devices: devices)
          state.incoming = ""
        case "Rotate sync keys", "Revoke device and rotate keys":
          devices.removeAll { $0 == state.removing }
          snapshot = try await zone.update(snapshot, owner: owner, devices: devices, rotate: true)
        case "Re-encrypt and retire old keys":
          snapshot = try await zone.rewriteAndVerify(owner: owner)
        case "Close legacy sync":
          try await zone.importLegacy(removeVerified: true)
          let latest = try await zone.load()
          guard latest.session.pin.digest == snapshot.session.pin.digest else {
            throw CocoaError(.fileWriteUnknown)
          }
          snapshot = try await zone.update(latest, owner: owner, devices: devices, phase: 2)
        default: break
        }
        state.manifest = snapshot.session.manifest
        state.owner = snapshot.session.canManage
        if action != "read" { state.message = "Completed. Choose Sync Now to refresh this device." }
      } catch { state.message = error.localizedDescription }
    }
  }
}
