import SwiftUI
import UniformTypeIdentifiers

// MARK: - Document Recovery Notices

/// Compact contextual notice displayed inside an affected Task, Note, or Journal detail view.
/// Preserves the document's normal appearance while surfacing a direct path to Library Recovery.
struct DocumentRecoveryNotice<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  let id: UUID

  var body: some View {
    let status = library.recoveryStatus(for: id)
    // Secondary editors share conflicts with the library that accepted the input.
    EditorDraftNotice(library: library.sourceLibrary ?? library, id: id)
      .id(id)
    if status.isReadOnly {
      HStack(spacing: 10) {
        Image(systemName: "exclamationmark.triangle")
          .font(.system(size: 14, weight: .medium))
          .foregroundStyle(HaruSemantic.waiting)
          .accessibilityHidden(true)
        Text(
          status == .libraryReadOnly
            ? "This library is temporarily read-only."
            : "This \(Record.domain.singular) is temporarily read-only."
        )
        .font(.callout)
        .foregroundStyle(.secondary)
        Spacer()
        HaruButton("Review…") {
          library.openRecovery(focus: id)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 9)
      .background(
        ToastStyle.noticeBackground,
        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .stroke(HaruSemantic.divider, lineWidth: 1)
      )
    }
  }
}

private struct EditorDraftNotice<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  let id: UUID
  @SwiftUI.State private var reviewing = false

  var body: some View {
    let drafts = library.conflictingEditorDrafts(for: id)
    if !drafts.isEmpty {
      HStack(spacing: 10) {
        Text("Unsaved edits are available only for this session.")
          .font(.callout)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        HaruButton("Review drafts…") { reviewing = true }
          .buttonStyle(.bordered)
          .controlSize(.small)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 9)
      .background(ToastStyle.noticeBackground, in: RoundedRectangle(cornerRadius: 10))
      .sheet(isPresented: $reviewing) {
        EditorDraftReview(drafts: drafts)
      }
    }
  }
}

private struct EditorDraftReview: View {
  let drafts: [EditorProjection.Publication]
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(spacing: 16) {
      HStack {
        Text("Unsaved drafts").font(.headline).accessibilityAddTraits(.isHeader)
        Spacer()
        HaruButton("Done") { dismiss() }
          .keyboardShortcut(.defaultAction)
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          Text("This document changed while you were typing. Select and copy any text you want to keep before this session ends. Reviewing drafts leaves the document unchanged.")
            .font(.callout)
            .foregroundStyle(.secondary)
          ForEach(drafts.indices.reversed(), id: \.self) { index in
            Divider()
            Text("Draft \(index + 1)")
              .font(.subheadline.weight(.semibold))
              .accessibilityAddTraits(.isHeader)
            if drafts[index].body.isEmpty {
              Text("No body text.").foregroundStyle(.secondary)
            } else {
              Text(verbatim: drafts[index].body)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
        }
      }
    }
    .padding(20)
    #if os(macOS)
      .frame(minWidth: 380, idealWidth: 520, minHeight: 300, idealHeight: 440)
    #endif
  }
}

// MARK: - Structured Recovery Model

private struct RecoverySnapshot {
  let title: String?
  let body: String
  let modified: Date?
  let collectionID: String?

  init?(jsonString: String?) {
    guard let jsonString,
      let obj = try? JSONSerialization.jsonObject(with: Data(jsonString.utf8)) as? [String: Any]
    else { return nil }
    let rawTitle = (obj["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    self.title = (rawTitle?.isEmpty == false) ? rawTitle : nil
    self.body = (obj["body"] as? String) ?? ""
    if let mod = obj["modified"] as? Double {
      self.modified = Date(timeIntervalSinceReferenceDate: mod)
    } else if let mod = obj["modified"] as? Int {
      self.modified = Date(timeIntervalSinceReferenceDate: Double(mod))
    } else {
      self.modified = nil
    }
    self.collectionID =
      (obj["collectionID"] as? String)
      ?? (obj["project"] as? String)
      ?? (obj["folder"] as? String)
  }
}

private struct RecoveryTicket: Decodable, Identifiable {
  let ticket: Int64
  let entity: String?
  let revision: Int64?
  let reason: String
  let reasonCode: String?
  let state: String?
  let original: String?
  let current: String?
  let readable: Bool
  let hasLocalVersion: Bool?
  let hasHistoryVersion: Bool?

  var id: Int64 { ticket }

  var localSnapshot: RecoverySnapshot? { RecoverySnapshot(jsonString: original) }
  var historySnapshot: RecoverySnapshot? { readable ? RecoverySnapshot(jsonString: current) : nil }

  func displayTitle(domain: Kind) -> String {
    if let t = localSnapshot?.title ?? historySnapshot?.title, !t.isEmpty { return t }
    return "Untitled \(domain.singular)"
  }

  var modifiedDate: Date? {
    localSnapshot?.modified ?? historySnapshot?.modified
  }

  var statusBadge: String {
    switch reasonCode {
    case "requiresNewerClient": "Update required"
    case "unsupportedLegacyFormat": "Older format"
    case "divergentContent": "Review required"
    default: readable ? "Review required" : "Recovery available"
    }
  }

  var headline: String {
    switch reasonCode {
    case "requiresNewerClient":
      return "Update required"
    case "unsupportedLegacyFormat":
      return "Older document format"
    case "divergentContent":
      return "Two versions are available"
    default:
      return readable ? "Two versions are available" : "History could not be verified"
    }
  }

  var explanation: String {
    switch reasonCode {
    case "requiresNewerClient":
      return "This document was edited with a newer version of Haru. Update the app before editing it here."
    case "unsupportedLegacyFormat":
      return "This document uses an older format. Try automatic recovery or review its saved content."
    case "divergentContent":
      return "Your saved content differs from the last verified version. Review both before continuing."
    default:
      return readable
        ? "Your saved content differs from the last verified version. Review both before continuing."
        : "Haru couldn’t verify this document’s sync history. The original record remains preserved on disk."
    }
  }
}

// MARK: - Master-Detail Library Recovery Workspace

struct LibraryRecoveryView<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  var initialEntityID: UUID? = nil

  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var phase

  @SwiftUI.State private var entries = [RecoveryTicket]()
  @SwiftUI.State private var selectedTicket: Int64?
  @SwiftUI.State private var comparing = false
  @SwiftUI.State private var showingBackupRestore = false
  @SwiftUI.State private var backupFiles = [URL]()
  @SwiftUI.State private var message: String?
  @SwiftUI.State private var exportFile: BackupFile?
  @SwiftUI.State private var exportFilename = "Haru-recovery-diagnostics.json"
  @SwiftUI.State private var exporting = false
  @SwiftUI.State private var selectingBackup = false
  @SwiftUI.State private var encryptedBackup: Data?
  @SwiftUI.State private var recoveryCode = ""

  private var selectedEntry: RecoveryTicket? {
    entries.first { $0.ticket == selectedTicket } ?? entries.first
  }

  var body: some View {
    #if os(macOS)
      macOSLayout
        .frame(minWidth: 680, idealWidth: 740, minHeight: 460, idealHeight: 540)
        .onAppear(perform: load)
        .onChange(of: phase) { if phase != .active { recoveryCode = "" } }
        .fileExporter(
          isPresented: $exporting, document: exportFile, contentType: .json,
          defaultFilename: exportFilename
        ) { result in
          exportFile = nil
          if case .failure(let error) = result { message = error.localizedDescription }
        }
        .fileImporter(isPresented: $selectingBackup, allowedContentTypes: [.data]) { result in
          handleBackupSelection(result)
        }
    #else
      iOSLayout
        .onAppear(perform: load)
        .onChange(of: phase) { if phase != .active { recoveryCode = "" } }
        .fileExporter(
          isPresented: $exporting, document: exportFile, contentType: .json,
          defaultFilename: exportFilename
        ) { result in
          exportFile = nil
          if case .failure(let error) = result { message = error.localizedDescription }
        }
        .fileImporter(isPresented: $selectingBackup, allowedContentTypes: [.data]) { result in
          handleBackupSelection(result)
        }
    #endif
  }

  // MARK: - macOS Master-Detail

  #if os(macOS)
    private var macOSLayout: some View {
      VStack(spacing: 0) {
        headerBar
        Divider()
        if library.restoredCopy || library.recoveryOnly || entries.isEmpty {
          ScrollView {
            VStack(alignment: .leading, spacing: 16) {
              libraryLevelBanner
              if showingBackupRestore && !library.restoredCopy {
                backupRestoreSection
              }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
          }
        } else {
          HStack(spacing: 0) {
            masterList
              .frame(width: 240)
              .background(Paper(sidebar: true))
            Divider()
            if let entry = selectedEntry {
              detailView(for: entry)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
              ContentUnavailableView(
                "Select a document",
                systemImage: "doc.text.magnifyingglass",
                description: Text("Choose a document on the left to review available versions.")
              )
              .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
          }
        }
        Divider()
        footerBar
      }
      .background(Paper())
    }
  #endif

  // MARK: - iOS List-to-Detail

  #if !os(macOS)
    private var iOSLayout: some View {
      NavigationStack {
        List {
          if let message {
            Section {
              Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
          }
          if library.restoredCopy || library.recoveryOnly || entries.isEmpty {
            Section {
              libraryLevelBanner
            }
          } else {
            Section {
              ForEach(entries) { entry in
                NavigationLink {
                  detailView(for: entry)
                    .navigationTitle(entry.displayTitle(domain: library.kind))
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                  masterRow(entry, selected: false)
                }
              }
            } header: {
              Text("Needs attention")
            } footer: {
              Text("The rest of your library remains available.")
            }
          }
          Section("Maintenance") {
            HaruButton("Retry automatic recovery") { perform("retry") }
              .disabled(library.hasDrafts)
            HaruButton("Export diagnostic archive…") { exportDiagnostics() }
            if !library.restoredCopy {
              DisclosureGroup("Restore local backup…", isExpanded: $showingBackupRestore) {
                backupRestoreSection
              }
            }
          }
        }
        .navigationTitle("Library Recovery")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            HaruButton("Done") { dismiss() }
          }
        }
      }
    }
  #endif

  // MARK: - Shared Header / Footer / Master List

  private var headerBar: some View {
    HStack(alignment: .center, spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text("Library Recovery")
          .font(.headline)
        Text(subtitleText)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      Spacer()
      HaruButton("Retry automatic recovery") { perform("retry") }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(library.hasDrafts)
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 14)
  }

  private var subtitleText: String {
    if library.restoredCopy {
      return "Viewing a restored local backup. Your original library is unchanged."
    }
    if library.recoveryOnly {
      return "Haru couldn’t finish updating the library. Editing and sync are paused."
    }
    if entries.isEmpty {
      return "Your library is healthy. No documents need attention."
    }
    let noun = entries.count == 1 ? "item needs" : "items need"
    return "\(entries.count) \(noun) attention. The rest of your library is available."
  }

  private var masterList: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 2) {
        Text("NEEDS ATTENTION")
          .font(.caption2.weight(.semibold))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 12)
          .padding(.top, 10)
          .padding(.bottom, 4)
        ForEach(entries) { entry in
          let isSelected = selectedEntry?.ticket == entry.ticket
          Button {
            selectedTicket = entry.ticket
            comparing = false
          } label: {
            masterRow(entry, selected: isSelected)
              .padding(.horizontal, 10)
              .padding(.vertical, 8)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(
                isSelected
                  ? RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(library.kind.tint.opacity(0.14))
                  : nil
              )
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .padding(.horizontal, 6)
        }
      }
      .padding(.bottom, 12)
    }
  }

  private func masterRow(_ entry: RecoveryTicket, selected: Bool) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(entry.displayTitle(domain: library.kind))
        .font(.subheadline.weight(selected ? .semibold : .medium))
        .foregroundStyle(.primary)
        .lineLimit(1)
      HStack(spacing: 6) {
        if let location = collectionName(for: entry) {
          Text(location)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer(minLength: 4)
        Text(entry.statusBadge)
          .font(.caption2.weight(.medium))
          .foregroundStyle(
            entry.reasonCode == "requiresNewerClient"
              ? HaruSemantic.waiting : .secondary
          )
      }
    }
  }

  private var footerBar: some View {
    HStack(spacing: 10) {
      HaruButton("Export diagnostic archive…") { exportDiagnostics() }
        .buttonStyle(.bordered)
        .controlSize(.small)
      if !library.restoredCopy {
        HaruButton(showingBackupRestore ? "Hide backups" : "Restore backup…") {
          showingBackupRestore.toggle()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
      }
      if let message {
        Text(message)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      Spacer()
      HaruButton("Done") { dismiss() }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .keyboardShortcut(.defaultAction)
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 12)
  }

  // MARK: - Detail Pane

  private func detailView(for entry: RecoveryTicket) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        // Document title & metadata
        VStack(alignment: .leading, spacing: 4) {
          Text(entry.displayTitle(domain: library.kind))
            .font(.title3.weight(.semibold))
          HStack(spacing: 6) {
            if let location = collectionName(for: entry) {
              Text(location)
            }
            if let date = entry.modifiedDate {
              if collectionName(for: entry) != nil { Text("·") }
              Text("Modified \(date.formatted(date: .abbreviated, time: .shortened))")
            }
          }
          .font(.caption)
          .foregroundStyle(.secondary)
        }

        // Plain-language explanation card
        VStack(alignment: .leading, spacing: 4) {
          Text(entry.headline)
            .font(.subheadline.weight(.semibold))
          Text(entry.explanation)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          ToastStyle.noticeBackground,
          in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .stroke(HaruSemantic.divider, lineWidth: 1)
        )

        // Version cards or unified comparison
        if entry.readable, let local = entry.localSnapshot, let history = entry.historySnapshot {
          HStack {
            HaruSegmentedControl(
              segments: [
                .init(false, title: "Versions"),
                .init(true, title: "Compare changes"),
              ],
              selection: $comparing,
              expand: false
            )
            Spacer()
          }
          if comparing {
            diffCard(previous: history, local: local)
          } else {
            versionCard(
              heading: "Local version",
              snapshot: local,
              buttonTitle: "Use this version"
            ) {
              perform("local", entry.ticket)
            }
            versionCard(
              heading: "Previous version",
              snapshot: history,
              buttonTitle: "Use this version"
            ) {
              perform("history", entry.ticket)
            }
          }
        } else if let local = entry.localSnapshot {
          versionCard(
            heading: "Preserved local content",
            snapshot: local,
            buttonTitle: nil,
            action: nil
          )
          if entry.reasonCode != "requiresNewerClient" {
            VStack(alignment: .leading, spacing: 8) {
              Text(
                "Creating a new \(library.kind.singular) preserves this readable content and its attachment references, but cannot retain the original sync history or collection links."
              )
              .font(.caption)
              .foregroundStyle(.secondary)
              HaruButton("Save as new \(library.kind.singular)") {
                perform("copy", entry.ticket)
              }
              .buttonStyle(.bordered)
              .controlSize(.small)
              .disabled(library.hasDrafts)
            }
          }
        }

        if showingBackupRestore && !library.restoredCopy {
          Divider()
          backupRestoreSection
        }
      }
      .padding(20)
      .frame(maxWidth: .infinity, alignment: .leading)
      .disabled(library.hasDrafts)
    }
  }

  private func versionCard(
    heading: String,
    snapshot: RecoverySnapshot,
    buttonTitle: String?,
    action: (() -> Void)?
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(heading)
          .font(.subheadline.weight(.semibold))
        Spacer()
        if let date = snapshot.modified {
          Text(date.formatted(date: .abbreviated, time: .shortened))
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      if let title = snapshot.title {
        Text(title)
          .font(.callout.weight(.medium))
      }
      Text(snapshot.body.isEmpty ? "No body text." : snapshot.body)
        .font(.callout)
        .foregroundStyle(snapshot.body.isEmpty ? .secondary : .primary)
        .lineLimit(10)
        .textSelection(.enabled)
      if let buttonTitle, let action {
        HStack {
          Spacer()
          HaruButton(verbatim: buttonTitle, action: action)
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.top, 2)
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Paper(sidebar: true), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .stroke(HaruSemantic.divider, lineWidth: 1)
    )
  }

  private func diffCard(previous: RecoverySnapshot, local: RecoverySnapshot) -> some View {
    let diffText = unifiedDiff(
      from: [previous.title, previous.body].compactMap { $0 }.joined(separator: "\n"),
      to: [local.title, local.body].compactMap { $0 }.joined(separator: "\n")
    )
    return VStack(alignment: .leading, spacing: 8) {
      Text("− Previous version    + Local version")
        .font(.caption)
        .foregroundStyle(.secondary)
      if diffText.isEmpty {
        Text("Visible title and text are identical.")
          .font(.callout)
          .foregroundStyle(.secondary)
      } else {
        Text(verbatim: diffText)
          .font(.system(.callout, design: .monospaced))
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Paper(sidebar: true), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .stroke(HaruSemantic.divider, lineWidth: 1)
    )
  }

  // MARK: - Library-Level & Backup Restore Sections

  @ViewBuilder
  private var libraryLevelBanner: some View {
    if library.restoredCopy {
      VStack(alignment: .leading, spacing: 10) {
        Text("Viewing restored local backup")
          .font(.headline)
        Text("This restored copy stays on this device with sync off. Your original library is unchanged.")
          .font(.callout)
          .foregroundStyle(.secondary)
        HaruButton("Open original library on next launch") {
          UserDefaults.standard.removeObject(forKey: Storage.restoredKey(library.kind))
          message = "Quit and reopen Haru to return to your original library."
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
      }
    } else if library.recoveryOnly {
      VStack(alignment: .leading, spacing: 10) {
        Text("Library update paused")
          .font(.headline)
        Text("You can read and export available documents. Editing and sync remain paused until the update succeeds.")
          .font(.callout)
          .foregroundStyle(.secondary)
        HaruButton("Retry update") { perform("retry") }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
          .disabled(library.hasDrafts)
      }
    } else {
      ContentUnavailableView(
        "No documents need attention",
        systemImage: "checkmark.circle",
        description: Text("All documents in this library are verified and syncing normally.")
      )
      .frame(maxWidth: .infinity)
      .padding(.vertical, 32)
    }
  }

  private var backupRestoreSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Restore a separate local copy")
        .font(.subheadline.weight(.semibold))
      Text("Opens on your next launch with sync off. Your original library stays untouched.")
        .font(.caption)
        .foregroundStyle(.secondary)
      ForEach(backupFiles, id: \.self) { file in
        if let stamp = TimeInterval(file.deletingPathExtension().lastPathComponent.dropFirst(6)) {
          HaruButton(verbatim: "Restore " + Date(timeIntervalSince1970: stamp).formatted()) {
            do { try restoreBackup(DailyBackup.readable(file, kind: library.kind)) }
            catch { message = error.localizedDescription }
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
        }
      }
      HaruButton("Choose encrypted backup…") { selectingBackup = true }
        .buttonStyle(.bordered)
        .controlSize(.small)
      if let encryptedBackup {
        HaruSecureField(
          title: "Original device recovery key",
          text: $recoveryCode,
          variant: .form
        )
        HaruButton("Restore local copy") {
          do {
            let key = try LibraryProtection(library.kind, recovery: recoveryCode)
            try restoreBackup(
              key.envelope(false, encryptedBackup, purpose: "backup", name: "archive-v1"))
            self.encryptedBackup = nil
            recoveryCode = ""
          } catch { message = error.localizedDescription }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .disabled(recoveryCode.isEmpty)
      }
    }
  }

  // MARK: - Helpers

  private func load() {
    if !library.recoveryOnly { perform("list") }
    if let focusID = initialEntityID?.uuidString,
      let match = entries.first(where: { $0.entity == focusID })
    {
      selectedTicket = match.ticket
    } else if selectedTicket == nil {
      selectedTicket = entries.first?.ticket
    }
    do { backupFiles = try DailyBackup.list(DailyBackup.folder(library.kind)) }
    catch { message = error.localizedDescription }
  }

  private func perform(_ command: String, _ ticket: Int64? = nil) {
    do {
      let request = try Storage.Request(
        library.kind, .documentRecovery(command: command, ticket: ticket))
      entries = try Storage.perform(request, as: RecoveryTicket.self).rows ?? []
      if command != "list" { library.refreshRecovery() }
      if !entries.contains(where: { $0.ticket == selectedTicket }) {
        selectedTicket = entries.first?.ticket
      }
      message = nil
    } catch {
      message = error.localizedDescription
    }
  }

  private func collectionName(for entry: RecoveryTicket) -> String? {
    guard let raw = entry.localSnapshot?.collectionID ?? entry.historySnapshot?.collectionID,
      !raw.isEmpty
    else { return nil }
    if let group = library.catalog.records.first(where: { $0.id == raw }) {
      return group.name
    }
    return raw
  }

  private func exportDiagnostics() {
    do {
      if entries.isEmpty {
        exportFile = BackupFile(data: try library.archiveData())
        exportFilename = "Haru-\(library.kind.rawValue)-archive.json"
      } else {
        let payload: [[String: Any]] = entries.map { entry in
          var dict: [String: Any] = [
            "ticket": entry.ticket,
            "reason": entry.reason,
            "readable": entry.readable,
          ]
          if let entity = entry.entity { dict["entity"] = entity }
          if let revision = entry.revision { dict["revision"] = revision }
          if let reasonCode = entry.reasonCode { dict["reasonCode"] = reasonCode }
          if let state = entry.state { dict["state"] = state }
          if let original = entry.original { dict["original"] = original }
          if let current = entry.current { dict["current"] = current }
          return dict
        }
        let data = try JSONSerialization.data(
          withJSONObject: ["domain": library.kind.rawValue, "tickets": payload],
          options: [.prettyPrinted, .sortedKeys]
        )
        exportFile = BackupFile(data: data)
        exportFilename = "Haru-\(library.kind.rawValue)-recovery-diagnostics.json"
      }
      exporting = true
    } catch {
      message = error.localizedDescription
    }
  }

  private func handleBackupSelection(_ result: Result<URL, Error>) {
    do {
      let url = try result.get()
      let access = url.startAccessingSecurityScopedResource()
      defer { if access { url.stopAccessingSecurityScopedResource() } }
      encryptedBackup = try Data(contentsOf: url)
    } catch {
      message = error.localizedDescription
    }
  }

  private func restoreBackup(_ data: Data) throws {
    try library.importArchive(data, asRecoveryCopy: true)
    message = "Backup restored. Quit and reopen Haru to open the local copy."
  }

  private func unifiedDiff(from oldText: String, to newText: String) -> String {
    let oldLines = oldText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let newLines = newText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let diff = newLines.difference(from: oldLines)
    if diff.isEmpty { return "" }
    var out = [String]()
    for change in diff {
      switch change {
      case .remove(_, let line, _): out.append("- " + line)
      case .insert(_, let line, _): out.append("+ " + line)
      }
    }
    return out.joined(separator: "\n")
  }
}
