import CloudKit
import Foundation
import Security

/// Exactly one engine for the owning application's private database.
actor CloudSync: CKSyncEngineDelegate {
  let domain: Kind
  let report: @MainActor @Sendable (String?) -> Void
  private var engine: CKSyncEngine?
  private var transport: DomainTransport?
  private var container: CKContainer?
  private var starting = false
  private var stopped = false
  private var keyRetry: Task<Void, Never>?
  private var keyAttempts = 0
  var waitingForKey: Bool { keyAttempts > 0 && !stopped }
  private var queue: [String: Storage.Packet] = [:]

  init(domain: Kind, report: @escaping @MainActor @Sendable (String?) -> Void) {
    self.domain = domain
    self.report = report
  }

  var isBound: Bool { engine != nil && !stopped }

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
      let state = try bridge.bind().map {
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
      if state == nil {
        active.state.add(pendingDatabaseChanges: [
          .saveZone(CKRecordZone(zoneID: DomainTransport.zone))
        ])
      }
      try enqueue()
      if !waitingForKey { await report(nil) }
    } catch {
      if (error as? CKError)?.code == .notAuthenticated {
        await pauseForAccountChange()
      } else {
        await report(error.localizedDescription)
      }
    }
  }

  // CKSyncEngine state is a scheduling hint. The Rust outbox is authoritative.
  private func enqueue() throws {
    guard !stopped, let engine, let transport else { return }
    let batch = try transport.pending()
    queue = Dictionary(uniqueKeysWithValues: batch.map { ($0.name, $0) })
    let scheduled = engine.state.pendingRecordZoneChanges
    let desired = batch.map {
      CKSyncEngine.PendingRecordZoneChange.saveRecord(DomainTransport.id($0.name))
    }
    let missing = desired.filter { !scheduled.contains($0) }
    if !missing.isEmpty { engine.state.add(pendingRecordZoneChanges: missing) }
    let stale = scheduled.filter { !desired.contains($0) }
    if !stale.isEmpty { engine.state.remove(pendingRecordZoneChanges: stale) }
  }
  func wake() async {
    if engine == nil {
      await start()
      return
    }
    do { try enqueue() } catch { await report(error.localizedDescription) }
  }
  func syncNow() async {
    await wake()
    guard !stopped, let engine else { return }
    do {
      try await engine.sendChanges()
      guard self.engine === engine else { return }
      try await engine.fetchChanges(.init(scope: .zoneIDs([DomainTransport.zone])))
      if self.engine === engine { await report(nil) }
    } catch {
      guard self.engine === engine else { return }
      if (error as? CKError)?.code == .notAuthenticated {
        await pauseForAccountChange()
      } else {
        await report(error.localizedDescription)
      }
    }
  }
  private func halt(_ reason: String) async {
    stopped = true
    let active = engine
    engine = nil
    queue.removeAll()
    Task { await active?.cancelOperations() }
    await report(reason)
  }

  // Keychain and CloudKit have independent delivery schedules. Drop the
  // failed engine before it can publish a cursor past an unreadable packet.
  // Only a missing key is retryable. Keep authentication failures terminal.
  private func pauseForKey(_ error: LibraryProtection.PendingSyncKey) async {
    let active = engine
    engine = nil
    queue.removeAll()
    Task { await active?.cancelOperations() }
    keyAttempts += 1
    if keyAttempts <= 5 {
      let delay = 3 << (keyAttempts - 1)
      keyRetry = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        await self?.retryIfWaiting()
      }
    }
    await report("Sync paused. " + error.localizedDescription)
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
    transport = nil
    container = nil
    queue.removeAll()
    Task { await active?.cancelOperations() }
    await report(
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
    guard !stopped, engine === syncEngine, let transport else { return nil }
    do {
      try await checkAccount()
      guard engine === syncEngine else { return nil }
      let records = try syncEngine.state.pendingRecordZoneChanges.compactMap {
        change -> CKRecord? in
        guard context.options.scope.contains(change), case .saveRecord(let id) = change,
          let packet = queue[id.recordName]
        else { return nil }
        return try transport.record(packet)
      }
      return records.isEmpty ? nil : CKSyncEngine.RecordZoneChangeBatch(recordsToSave: records)
    } catch {
      guard engine === syncEngine else { return nil }
      if (error as? CKError)?.code == .notAuthenticated {
        await pauseForAccountChange()
      } else {
        await report(error.localizedDescription)
      }
      return nil
    }
  }

  func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
    guard !stopped, engine === syncEngine, let transport else { return }
    do {
      switch event {
      case .accountChange(let change):
        if case .signIn(let user) = change.changeType, user.recordName == transport.account {
          return
        }
        await pauseForAccountChange()
      case .stateUpdate(let state):
        // Every preceding fetched packet is durable before this cursor can advance.
        try transport.persist(JSONEncoder().encode(state.stateSerialization))
      case .fetchedRecordZoneChanges(let changes):
        try await checkAccount()
        guard engine === syncEngine else { return }
        var changed = false
        for modification in changes.modifications
        where modification.record.recordID.zoneID == DomainTransport.zone {
          let packet = try transport.decode(modification.record)
          if try transport.receive(packet) { changed = true }
        }
        if changed {
          notify_post(domain.scheme + ".changed")
          await report(nil)
        }
      case .didFetchChanges:
        if waitingForKey {
          keyAttempts = 0
          await report(nil)
        }
      case .sentRecordZoneChanges(let changes):
        var saved = changes.savedRecords.map { $0.recordID.recordName }
        for failure in changes.failedRecordSaves {
          switch failure.error.code {
          case .serverRecordChanged:
            guard let server = failure.error.serverRecord,
              let original = queue[server.recordID.recordName],
              try transport.decode(server) == original
            else { throw failure.error }
            saved.append(server.recordID.recordName)
          case .zoneNotFound:
            syncEngine.state.add(pendingDatabaseChanges: [
              .saveZone(CKRecordZone(zoneID: DomainTransport.zone))
            ])
          default: await report(failure.error.localizedDescription)
          }
        }
        guard engine === syncEngine else { return }
        try transport.acknowledge(saved)
        for name in saved where (queue[name]?.payload.count ?? 0) > DomainTransport.inlineLimit - 96 {
          try? FileManager.default.removeItem(at: transport.assetURL(name))
        }
        try enqueue()
      case .sentDatabaseChanges(let changes):
        if let failure = changes.failedZoneSaves.first {
          await report(failure.error.localizedDescription)
        }
      case .fetchedDatabaseChanges(let changes):
        if changes.deletions.contains(where: { $0.zoneID == DomainTransport.zone }) {
          await halt("The iCloud zone was removed. Local data is intact. Sync paused.")
        }
      default: break
      }
    } catch {
      // Fail closed: never save a cursor after a failed import or account check.
      guard engine === syncEngine else { return }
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
