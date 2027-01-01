import CloudKit
import Foundation
import Security

/// Exactly one engine for the owning application's private database.
actor CloudSync: CKSyncEngineDelegate {
  let domain: Kind
  private let presentation: SyncRefresh
  private var engine: CKSyncEngine?
  private var transport: DomainTransport?
  private var container: CKContainer?
  private var secure: SecureZone?
  private var uploading = false
  private var repeatUpload = false
  private static let cursorPrefix = Data("HARU-CURSOR-3".utf8)
  private var keyRetry: Task<Void, Never>?
  private var keyAttempts = 0
  private var quarantineProblem: String?
  var waitingForKey: Bool { keyAttempts > 0 && !stopped }
  private var starting = false
  private var stopped = false

  init(domain: Kind, report: @escaping @MainActor @Sendable (String?) -> Void) {
    self.domain = domain
    presentation = SyncRefresh(notify: { notify_post(domain.scheme + ".changed") }, report: report)
  }

  var isBound: Bool { engine != nil && !stopped }
  var hasQuarantine: Bool { quarantineProblem != nil }

  func start() async {
    guard !starting, !stopped, engine == nil else { return }
    keyRetry?.cancel()
    keyRetry = nil
    starting = true
    defer { starting = false }
    do {
      let cloud = CKContainer(identifier: "iCloud.dev.ianpark.haru-" + domain.rawValue.lowercased())
      guard try await cloud.accountStatus() == .available else { throw CKError(.notAuthenticated) }
      let owner = try await cloud.userRecordID().recordName
      let bridge = DomainTransport(domain: domain, account: owner)
      var binding = try bridge.bind()
      quarantineProblem = binding.quarantineReason.map {
        "An incoming change was kept for recovery. " + $0
      }
      var encoded = binding.state
      guard let key = try LibraryProtection.current(domain) else {
        throw CocoaError(.fileReadNoPermission)
      }
      let zone = SecureZone(cloud: cloud, transport: bridge, local: key)
      let first = try await zone.load(create: true, write: false)
      if DomainTransport.secure && first.session.manifest.policy.phase == 0
        && first.session.manifest.policy.epoch == 1 && first.session.manifest.policy.writer == 3
        && (first.session.canManage || first.session.manifest.policy.format == SecurityManifest.FormatPolicy())
      {
        try await zone.importLegacy()
        binding = try bridge.bind()
        if let reason = binding.quarantineReason {
          quarantineProblem = "An incoming change was kept for recovery. " + reason
        }
      }
      secure = zone
      encoded = encoded.flatMap {
        $0.starts(with: Self.cursorPrefix) ? Data($0.dropFirst(Self.cursorPrefix.count)) : nil
      }
      let state = try encoded.map {
        try JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0)
      }
      container = cloud
      transport = bridge
      let base = CKSyncEngine.Configuration(
        database: cloud.privateCloudDatabase, stateSerialization: state, delegate: self)
      #if HARU_LIVE_TEST
        var configuration = base
        configuration.automaticallySync = false
      #elseif os(iOS) && DEBUG && HARU_APP_GROUPS
        var configuration = base
        if Live.active { configuration.automaticallySync = false }
      #else
        let configuration = base
      #endif
      let active = CKSyncEngine(configuration)
      engine = active
      try await flush()
      if !waitingForKey { await presentation.report(quarantineProblem) }
    } catch {
      if let pending = error as? LibraryProtection.PendingSyncKey {
        await pauseForKey(pending)
      } else if (error as? CKError)?.code == .notAuthenticated {
        await pauseForAccountChange()
      } else {
        await presentation.report(error.localizedDescription)
      }
    }
  }

  // CKSyncEngine handles push and fetch. CloudKit writes go through the
  // atomic manifest transaction. The durable Rust outbox owns retries.
  private func flush() async throws {
    guard let secure else { throw CKError(.notAuthenticated) }
    if uploading {
      repeatUpload = true
      return
    }
    uploading = true
    defer { uploading = false }
    repeat {
      repeatUpload = false
      let batch = try secure.transport.pending()
      if !batch.isEmpty { repeatUpload = true }
      for packet in batch {
        try Task.checkCancellation()
        guard !stopped, engine != nil else { throw CancellationError() }
        try await secure.upload(packet)
        try await checkAccount()
        try secure.transport.acknowledge([packet.name])
      }
    } while repeatUpload
  }
  func wake() async {
    if engine == nil {
      await start()
      return
    }
    do { try await flush() } catch { await presentation.report(error.localizedDescription) }
  }
  @discardableResult func syncNow() async -> Bool {
    if stopped && engine == nil { stopped = false }
    if engine == nil { await start() }
    guard !stopped, let engine else { return false }
    do {
      try await flush()
      guard self.engine === engine else { return false }
      try await engine.fetchChanges(.init(scope: .zoneIDs([DomainTransport.zone])))
      guard self.engine === engine else { return false }
      await presentation.report(quarantineProblem)
      return true
    } catch {
      guard self.engine === engine else { return false }
      if let pending = error as? LibraryProtection.PendingSyncKey {
        await pauseForKey(pending)
      } else if (error as? CKError)?.code == .notAuthenticated {
        await pauseForAccountChange()
      } else {
        await presentation.report(error.localizedDescription)
      }
    }
    return false
  }
  private func halt(_ reason: String) async {
    stopped = true
    let active = engine
    engine = nil
    Task { await active?.cancelOperations() }
    await presentation.report(reason)
  }

  // Keychain and CloudKit have independent delivery schedules. Drop the
  // failed engine before it can publish a cursor past an unreadable packet.
  // Only a missing key is retryable. Keep authentication failures terminal.
  private func pauseForKey(_ error: LibraryProtection.PendingSyncKey) async {
    let active = engine
    engine = nil
    secure = nil
    transport = nil
    container = nil
    Task { await active?.cancelOperations() }
    keyAttempts += 1
    if keyAttempts <= 5 {
      let delay = 3 << (keyAttempts - 1)
      keyRetry = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        await self?.retryIfWaiting()
      }
    }
    await presentation.report("Sync paused. " + error.localizedDescription)
  }

  private func retryIfWaiting() async {
    guard !Task.isCancelled, waitingForKey, engine == nil, !starting else { return }
    keyRetry = nil
    await syncNow()
  }

  // An Apple Account change is recoverable. Keep the local library bound to its
  // original account, while allowing a later sign-in to restart the engine.
  private func pauseForAccountChange() async {
    keyRetry?.cancel()
    keyRetry = nil
    keyAttempts = 0
    let active = engine
    engine = nil
    secure = nil
    transport = nil
    container = nil
    Task { await active?.cancelOperations() }
    await presentation.report(
      "Sync paused because the Apple Account changed. Switch back to the account this library used to sync, then choose Sync Now."
    )
  }
  private func checkAccount() async throws {
    guard let container, let transport,
      try await container.userRecordID().recordName == transport.account, !stopped
    else { throw CKError(.notAuthenticated) }
  }

  func nextRecordZoneChangeBatch(
    _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
  ) async -> CKSyncEngine.RecordZoneChangeBatch? {
    nil
  }

  func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
    guard !stopped, engine === syncEngine, let transport, let secure else { return }
    do {
      switch event {
      case .accountChange(let change):
        if case .signIn(let user) = change.changeType, user.recordName == transport.account {
          return
        }
        await pauseForAccountChange()
      case .stateUpdate(let state):
        // Every preceding fetched packet is durable before this cursor can advance.
        try transport.persist(Self.cursorPrefix + JSONEncoder().encode(state.stateSerialization))
      case .fetchedRecordZoneChanges(let changes):
        try await checkAccount()
        let snapshot = try await secure.load(write: false)
        guard !stopped, engine === syncEngine else { return }
        var changed = false
        var quarantined = false
        for modification in changes.modifications
        where modification.record.recordID.zoneID == DomainTransport.zone {
          if modification.record.recordID == secure.controlID { continue }
          let packet = try secure.packet(modification.record, session: snapshot.session)
          let result = try transport.receive(packet)
          changed = changed || result.changed
          if let reason = result.quarantineReason {
            quarantined = true
            if quarantineProblem == nil {
              quarantineProblem = "An incoming change was kept for recovery. " + reason
            }
          }
        }
        if changed { await presentation.changed() }
        if quarantined { await presentation.report(quarantineProblem) }
      case .didFetchChanges:
        if waitingForKey {
          keyAttempts = 0
        }
        await presentation.report(quarantineProblem)
      case .fetchedDatabaseChanges(let changes):
        if changes.deletions.contains(where: { $0.zoneID == DomainTransport.zone }) {
          await halt("The iCloud zone was removed. Local data is intact. Sync paused.")
        }
      default: break
      }
    } catch {
      guard engine === syncEngine else { return }
      // Fail closed: never save a cursor after a failed import or account check.
      if let pending = error as? LibraryProtection.PendingSyncKey {
        await pauseForKey(pending)
      } else if (error as? CKError)?.code == .notAuthenticated {
        await pauseForAccountChange()
      } else {
        await halt("Sync paused. " + error.localizedDescription)
      }
    }
  }
}

#if os(macOS)
  extension CloudSync {
    nonisolated static func provisioned(_ kind: Kind) -> Bool {
      guard !Kind.isTest, ProcessInfo.processInfo.environment["HARU_TEST_DIR"] == nil,
        let task = SecTaskCreateFromSelf(nil),
        let ids = SecTaskCopyValueForEntitlement(
          task, "com.apple.developer.icloud-container-identifiers" as CFString, nil) as? [String],
        let services = SecTaskCopyValueForEntitlement(
          task, "com.apple.developer.icloud-services" as CFString, nil) as? [String]
      else { return false }
      return services.contains("CloudKit")
        && ids.contains("iCloud.dev.ianpark.haru-" + kind.rawValue.lowercased())
    }
  }
#endif
