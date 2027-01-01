import CloudKit
import CryptoKit
import Foundation

/// Only this zone accepts v3 writes. Every write transaction includes the
/// fetched manifest with its original change tag, fencing stale senders.
struct SecureZone: Sendable {
  let cloud: CKContainer
  let transport: DomainTransport
  let local: LibraryProtection
  var db: CKDatabase { cloud.privateCloudDatabase }
  static let control = "security-v3"
  var controlID: CKRecord.ID { DomainTransport.id(Self.control) }
  var account: String { transport.account }
  typealias Snapshot = (record: CKRecord, session: SecuritySession)

  func check() async throws {
    guard try await cloud.userRecordID().recordName == account else {
      throw CKError(.notAuthenticated)
    }
  }
  func read(_ record: CKRecord, write: Bool, recovery: LibraryProtection? = nil) throws -> Snapshot
  {
    guard record.recordID == controlID, record.recordType == DomainTransport.recordType,
      let bytes = record["payload"] as? Data
    else { throw CocoaError(.fileReadCorruptFile) }
    let session = try SecuritySession.open(
      bytes, local: local, account: account,
      previous: local.pinned(account), recovery: recovery ?? local.authority(), write: write)
    try local.pin(session)
    return (record, session)
  }
  func load(create: Bool = false, write: Bool = true, recovery: LibraryProtection? = nil)
    async throws -> Snapshot
  {
    try await check()
    do {
      return try read(await db.record(for: controlID), write: write, recovery: recovery)
    } catch let error as CKError where create && [.zoneNotFound, .unknownItem].contains(error.code)
    {
      guard try local.pinned(account) == nil else {
        throw LibraryProtection.Failure("Missing security manifest. Sync paused.")
      }
      if error.code == .zoneNotFound {
        _ = try await db.save(CKRecordZone(zoneID: DomainTransport.zone))
      }
      let record = CKRecord(recordType: DomainTransport.recordType, recordID: controlID)
      record["payload"] = try SecuritySession.create(local, account: account) as NSData
      do { _ = try await commit([record]) } catch {
        // A simultaneous creator may have won. Only accept the server winner.
        guard let winner = try? await db.record(for: controlID) else { throw error }
        return try read(winner, write: write)
      }
      return try await load(write: write)
    }
  }
  @discardableResult
  func commit(_ records: [CKRecord]) async throws -> [CKRecord] {
    try await check()
    let result = try await db.modifyRecords(
      saving: records, deleting: [],
      savePolicy: .ifServerRecordUnchanged, atomically: true)
    return try records.map { record in
      guard let saved = result.saveResults[record.recordID] else { throw CKError(.internalError) }
      return try saved.get()
    }
  }
  func packet(_ record: CKRecord, session: SecuritySession) throws -> Storage.Packet {
    let wire = try DomainTransport.packet(record)
    let clear = try session.keys.crypt(false, packet: wire, session: session)
    return .init(name: wire.name, payload: clear)
  }
  // Upgrade before pinning the digest for a multi-packet import. The server
  // record change tag also fences writers still holding the previous policy.
  private func writableSnapshot(_ snapshot: Snapshot) async throws -> Snapshot {
    guard snapshot.session.manifest.policy.format != SecurityManifest.FormatPolicy() else {
      return snapshot
    }
    let bytes = try snapshot.session.upgradeDocumentFormat(owner: local.authority())
    snapshot.record["payload"] = bytes as NSData
    let saved = try await commit([snapshot.record])
    guard let record = saved.first else { throw CocoaError(.fileWriteUnknown) }
    return try read(record, write: true)
  }
  func upload(_ value: Storage.Packet) async throws {
    for attempt in 0...3 {
      do {
        let snapshot = try await writableSnapshot(load())
        return try await put(value, snapshot: snapshot)
      } catch let error as CKError
        where attempt < 3
        && [.serverRecordChanged, .batchRequestFailed, .partialFailure].contains(error.code)
      {
        try await Task.sleep(for: .milliseconds(100 * (1 << attempt)))
      }
    }
  }
  func put(_ packet: Storage.Packet, snapshot: Snapshot, replacing: CKRecord? = nil) async throws {
    guard snapshot.session.manifest.policy.format == SecurityManifest.FormatPolicy() else {
      throw LibraryProtection.Failure("Upgrade the library document format before publishing changes.")
    }
    let id = DomainTransport.id(packet.name)
    guard
      packet.name == "u1-"
        + Data(SHA256.hash(data: packet.payload)).hex
    else { throw CocoaError(.fileReadCorruptFile) }
    let record = replacing ?? CKRecord(recordType: DomainTransport.recordType, recordID: id)
    let bytes = try snapshot.session.keys.crypt(true, packet: packet, session: snapshot.session)
    var temporary: URL?
    defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
    if bytes.count > DomainTransport.inlineLimit {
      let url = try transport.assetURL(packet.name).appendingPathExtension(UUID().uuidString)
      temporary = url
      try bytes.write(to: url, options: .atomic)
      record["payload"] = nil
      record["asset"] = CKAsset(fileURL: url)
    } else {
      record["asset"] = nil
      record["payload"] = bytes as NSData
    }
    guard let controlBytes = snapshot.record["payload"] as? Data else {
      throw CocoaError(.fileReadCorruptFile)
    }
    snapshot.record["payload"] = controlBytes as NSData
    do { try await commit([snapshot.record, record]) } catch {
      // A lost response or another uploader can leave a valid immutable copy.
      let current = try await load()
      guard current.session.pin.digest == snapshot.session.pin.digest,
        let server = try? await db.record(for: id),
        try self.packet(server, session: current.session) == packet
      else { throw error }
      if try !DomainTransport.packet(server).payload.starts(
        with: bytes.prefix(LibraryProtection.v3.count + 11))
      {
        guard replacing == nil else { throw error }
        try await put(packet, snapshot: current, replacing: server)
      }
    }
  }
}

extension SecureZone {
  static func existing(_ kind: Kind) async throws -> Self {
    guard DomainTransport.secure, let local = try LibraryProtection.current(kind) else {
      throw CocoaError(.fileReadNoPermission)
    }
    let cloud = CKContainer(identifier: "iCloud.dev.ianpark.haru-" + kind.rawValue.lowercased())
    let transport = DomainTransport(
      domain: kind, account: try await cloud.userRecordID().recordName)
    // An account check without binding an unconfigured library.
    _ = try transport.pending()
    return Self(cloud: cloud, transport: transport, local: local)
  }
  func update(
    _ snapshot: Snapshot, owner: LibraryProtection, devices: [Data],
    rotate: Bool = false, phase: Int? = nil, retire: Bool = false
  ) async throws -> Snapshot {
    let bytes = try snapshot.session.change(
      owner: owner, devices: devices, rotate: rotate,
      phase: phase, retire: retire)
    snapshot.record["payload"] = bytes as NSData
    _ = try await commit([snapshot.record])
    return try await load(recovery: owner)
  }
  // A checkpoint belongs to one account, library, job and manifest generation.
  // A crash before committing a page simply replays its immutable records.
  func scan(
    zone: CKRecordZone.ID, job: String, session: SecuritySession,
    resume: Bool = true, each: (CKRecord) async throws -> Void
  ) async throws {
    let name = job + "-" + String(session.manifest.policy.generation)
    let path = try Storage.directory(local.domain.rawValue).appending(path: "migration-" + name)
    let fm = FileManager.default
    var token: CKServerChangeToken?
    if resume && fm.fileExists(atPath: path.path) {
      let clear = try local.envelope(
        false, Data(contentsOf: path), purpose: "checkpoint",
        name: name, library: session.manifest.library)
      token = try NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: clear)
    }
    while true {
      try Task.checkCancellation()
      try await check()
      let page:
        (
          modificationResultsByID: [CKRecord.ID: Result<
            CKDatabase.RecordZoneChange.Modification, Error
          >],
          deletions: [CKDatabase.RecordZoneChange.Deletion], changeToken: CKServerChangeToken,
          moreComing: Bool
        )
      do {
        page = try await db.recordZoneChanges(inZoneWith: zone, since: token, resultsLimit: 16)
      } catch let error as CKError where error.code == .changeTokenExpired && token != nil {
        token = nil
        continue
      } catch let error as CKError where error.code == .zoneNotFound && zone != DomainTransport.zone
      {
        return
      }
      for (id, result) in page.modificationResultsByID where id != controlID {
        try Task.checkCancellation()
        try await each(result.get().record)
      }
      token = page.changeToken
      if resume {
        let data = try NSKeyedArchiver.archivedData(
          withRootObject: page.changeToken, requiringSecureCoding: true)
        try local.envelope(
          true, data, purpose: "checkpoint", name: name,
          library: session.manifest.library
        ).write(to: path, options: .atomic)
      }
      if !page.moreComing { break }
    }
  }
  func importLegacy(removeVerified: Bool = false) async throws {
    guard DomainTransport.secure else { throw CocoaError(.fileReadNoPermission) }
    let zone = CKRecordZone.ID(zoneName: "HaruData", ownerName: CKCurrentUserDefaultName)
    let loaded = try await load()
    guard loaded.session.manifest.policy.phase < 2 else {
      throw LibraryProtection.Failure("The legacy import window has closed.")
    }
    guard !removeVerified || loaded.session.canManage else {
      throw CocoaError(.fileWriteNoPermission)
    }
    let initial = try await writableSnapshot(loaded)
    try await scan(zone: zone, job: "legacy", session: initial.session, resume: !removeVerified) {
      record in
      guard record.recordType == DomainTransport.recordType, record.recordID.zoneID == zone else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let data: Data
      if let value = record["payload"] as? Data {
        data = value
      } else if let url = (record["asset"] as? CKAsset)?.fileURL {
        data = try Data(contentsOf: url)
      } else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let name = record.recordID.recordName
      let bytes =
        data.starts(with: Data("HARU-SEALED-".utf8)) ? try local.openCloud(data, name: name) : data
      let packet = Storage.Packet(name: name, payload: bytes)
      let current = try await load()
      guard current.session.pin.digest == initial.session.pin.digest else {
        throw CKError(.serverRecordChanged)
      }
      guard name == "u1-" + Data(SHA256.hash(data: bytes)).hex
      else { throw CocoaError(.fileReadCorruptFile) }
      let imported = try transport.receive(packet)
      if imported.changed { notify_post(local.domain.scheme + ".changed") }
      let target = DomainTransport.id(name)
      do {
        guard try self.packet(await db.record(for: target), session: current.session) == packet
        else {
          throw CocoaError(.fileReadCorruptFile)
        }
      } catch let error as CKError where error.code == .unknownItem {
        try await upload(packet)
        guard try self.packet(await db.record(for: target), session: current.session) == packet
        else {
          throw CocoaError(.fileReadCorruptFile)
        }
      }
      if removeVerified {
        try await check()
        guard try await db.record(for: record.recordID).recordChangeTag == record.recordChangeTag
        else { throw CKError(.serverRecordChanged) }
        _ = try await db.deleteRecord(withID: record.recordID)
      }
    }
  }
  func rewriteAndVerify(owner: LibraryProtection) async throws -> Snapshot {
    let start = try await load(recovery: owner)
    guard start.session.canManage else { throw CocoaError(.fileWriteNoPermission) }
    let epoch = start.session.manifest.policy.epoch
    for verify in [false, true] {
      try await scan(
        zone: DomainTransport.zone, job: "rewrite", session: start.session, resume: !verify
      ) { record in
        let original = try packet(record, session: start.session)
        let wire = try DomainTransport.packet(record)
        let number = wire.payload.dropFirst(LibraryProtection.v3.count + 3).prefix(8)
          .reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        if number == epoch { return }
        guard !verify else { throw CocoaError(.fileReadCorruptFile) }
        let current = try await load(recovery: owner)
        guard current.session.pin.digest == start.session.pin.digest else {
          throw CKError(.serverRecordChanged)
        }
        try await put(original, snapshot: current, replacing: record)
        let saved = try await db.record(for: record.recordID)
        guard try packet(saved, session: current.session) == original else {
          throw CocoaError(.fileReadCorruptFile)
        }
      }
    }
    let latest = try await load(recovery: owner)
    guard latest.session.pin.digest == start.session.pin.digest else {
      throw CKError(.serverRecordChanged)
    }
    return try await update(
      latest, owner: owner, devices: latest.session.manifest.recipients.map(\.device),
      phase: max(1, latest.session.manifest.policy.phase), retire: true)
  }
}
