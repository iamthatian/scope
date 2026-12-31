import SwiftUI

struct DataSettings<Record: Entity, Sync: View>: View {
  @ObservedObject var library: Library<Record>
  @ViewBuilder let sync: () -> Sync
  @SwiftUI.State private var detail: Detail?
  @SwiftUI.State private var hasKey = false

  private enum Detail: Int, Identifiable {
    case account, security, recovery, libraryRecovery, backups, importing, exporting
    var id: Int { rawValue }
  }

  var body: some View {
    SettingsSection(title: "iCloud Sync") {
      sync()
      HaruButton.navigation(title: "Account and sync details", icon: "person.icloud") {
        detail = .account
      }
    }
    SettingsSection(title: "Security") {
      SettingsRow(title: "Library encryption") {
        HaruButton(hasKey && library.ready ? "Enabled" : "Check status") { detail = .security }
          .buttonStyle(.haru(.secondary, scale: .compact))
          .accessibilityHint("Show security details")
      }
      SettingsRow(title: "Recovery key") {
        HaruButton("Manage") { detail = .recovery }.buttonStyle(.haru(.secondary, scale: .compact))
      }
    }
    BackupSummary(state: library.backups) { detail = .backups }
    SettingsSection(title: "Library maintenance") {
      SettingsRow(title: "Library Recovery") {
        HaruButton(library.needsRecovery ? "Review…" : "Open") {
          detail = .libraryRecovery
        }
        .buttonStyle(.haru(.secondary, scale: .compact))
      }
      Text(libraryRecoverySummary)
        .font(HaruTypography.supporting)
        .foregroundStyle(library.needsRecovery ? HaruSemantic.waiting : HaruColors.textSecondary)
    }
    SettingsSection(title: "Data portability") {
      HaruButton.navigation(title: "Import data", icon: "square.and.arrow.down") {
        detail = .importing
      }
      HaruButton.navigation(title: "Export data", icon: "square.and.arrow.up") {
        detail = .exporting
      }
    }
    .onAppear(perform: checkKey)
    .sheet(item: $detail, onDismiss: checkKey) { page in
      Group {
      switch page {
      case .account:
        SettingsSheet(title: "iCloud Sync") {
          Text(
            "Each Haru library stays linked to the Apple Account it first synced with. If sync pauses after an account change, switch back to the original account and choose Sync now."
          )
          sync()
        }
      case .security:
        SettingsSheet(title: "Security") {
          Text(
            hasKey && library.ready
              ? "Your library is encrypted on this device."
              : "Library encryption could not be verified. Check your recovery key before continuing."
          )
          Text(
            "The initial sync key uses iCloud Keychain. Keep encrypted backups and their recovery key separately."
          )
          SyncSecurityControls(kind: library.kind)
        }
      case .recovery:
        SettingsSheet(title: "Recovery key") { ProtectionControls(library: library) }
      case .libraryRecovery:
        LibraryRecoveryView(library: library)
      case .backups:
        SettingsSheet(title: "Manage backups") {
          BackupControls(state: library.backups, library: library)
        }
      case .importing, .exporting:
        TextExchange(
          w: library, rows: library.items.filter { !$0.trashed },
          mode: page == .importing ? .importing : .exporting
        ) { row in
          library.selected = row.id
        }.haruTooltipHost()
      }
      }
      .haruTooltipHost()
    }
  }

  private var libraryRecoverySummary: String {
    switch library.libraryHealth {
    case .healthy:
      return "All documents verified"
    case .isolatedItems(let count):
      let noun = count == 1 ? "item needs" : "items need"
      return "\(count) \(noun) attention"
    case .readOnlyUpgrade:
      return "Library is temporarily read-only"
    case .restoredCopy:
      return "Viewing restored local backup"
    }
  }

  private func checkKey() {
    hasKey = (try? LibraryProtection.current(library.kind)) != nil
  }
}

private struct BackupSummary<Record: Entity>: View {
  @ObservedObject var state: BackupState<Record>
  let manage: () -> Void

  var body: some View {
    SettingsSection(title: "Backups") {
      HaruSwitch(
        title: "Automatic local backups", isOn: Binding(get: { state.enabled }, set: state.enable)
      )
      .disabled(state.busy)
      if let message = state.message {
        Text(message).foregroundStyle(HaruColors.destructive)
      } else if state.enabled {
        Text("Keep up to seven encrypted daily snapshots on this device.")
          .font(HaruTypography.supporting).foregroundStyle(HaruColors.textSecondary)
      }
      HaruButton.navigation(title: "Manage backups", icon: "clock.arrow.circlepath", action: manage)
    }
  }
}

struct SyncStatusRow: View {
  var enabled: Bool = true
  var available: Bool = true
  let busy: Bool
  let lastSync: Date?
  let problem: String?
  let action: () -> Void

  var body: some View {
    if available {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text(
            busy
              ? "Syncing…" : problem != nil ? "Sync needs attention" : enabled ? "Enabled" : "Off")
          if let lastSync {
            Text("Last synced \(lastSync, style: .relative) ago").font(HaruTypography.supporting)
              .foregroundStyle(HaruColors.textSecondary)
          }
        }
        Spacer()
        HaruButton(enabled ? "Sync now" : "Enable iCloud sync…", action: action)
          .buttonStyle(.haru(.secondary, scale: .compact, isPending: busy)).disabled(busy)
      }.frame(minHeight: 38)
      if let problem {
        Text(problem).foregroundStyle(HaruColors.destructive).textSelection(.enabled)
      }
    } else {
      Text("iCloud sync is unavailable in this build.").foregroundStyle(HaruColors.textSecondary)
    }
  }
}
