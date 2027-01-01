import CloudKit
import Foundation

/// CloudKit only sees an opaque, content-addressed Rust payload.
struct DomainTransport: Sendable {
  struct ImportResult: Sendable {
    let changed: Bool
    let quarantineReason: String?
  }
  struct BindResult: Sendable {
    let state: Data?
    let quarantineReason: String?
  }
  let domain: Kind
  let account: String
  #if HARU_LIVE_TEST
    static let zone = CKRecordZone.ID(
      zoneName: "HaruTest-" + Live.run, ownerName: CKCurrentUserDefaultName)
  #elseif os(iOS) && DEBUG && HARU_APP_GROUPS
    static let zone = CKRecordZone.ID(zoneName: Live.active ? "HaruTest-" + Live.run : "HaruSecureV3",
      ownerName: CKCurrentUserDefaultName)
  #else
    static let zone = CKRecordZone.ID(zoneName: "HaruSecureV3", ownerName: CKCurrentUserDefaultName)
  #endif
  static var secure: Bool { zone.zoneName == "HaruSecureV3" }
  static let recordType = "UpdateBatch"
  static let inlineLimit = 700_000

  private func send(_ operation: HaruOperation) throws -> Storage.Reply<String> {
    try Storage.perform(Storage.Request(domain, operation), as: String.self)
  }
  func bind() throws -> BindResult {
    let reply = try send(.syncBind(account: account))
    return BindResult(
      state: reply.state,
      quarantineReason: reply.quarantined == true ? reply.reason : nil)
  }
  func persist(_ state: Data) throws {
    _ = try send(.syncState(account: account, state: state.base64EncodedString()))
  }
  func pending() throws -> [Storage.Packet] { try send(.syncPending(account: account)).records ?? [] }
  func acknowledge(_ names: [String]) throws { _ = try send(.syncAck(account: account, names: names)) }
  func receive(_ packet: Storage.Packet) throws -> ImportResult {
    let reply = try send(.syncImport(account: account, name: packet.name, payload: packet.payload.base64EncodedString()))
    return ImportResult(
      changed: reply.changed == true,
      quarantineReason: reply.quarantined == true ? reply.reason : nil)
  }
  static func id(_ name: String) -> CKRecord.ID { .init(recordName: name, zoneID: zone) }
  func record(_ packet: Storage.Packet) throws -> CKRecord {
    guard !Self.secure || Kind.isTest || ProcessInfo.processInfo.environment["HARU_TEST_DIR"] != nil else {
      throw CocoaError(.fileWriteNoPermission)
    }
    let record = CKRecord(recordType: Self.recordType, recordID: Self.id(packet.name))
    let key = try LibraryProtection.current(domain)
    let bytes = try key?.sealCloud(packet.payload, name: packet.name) ?? packet.payload
    if bytes.count <= Self.inlineLimit {
      record["payload"] = bytes as NSData
    } else {
      let url = try assetURL(packet.name)
      try bytes.write(to: url, options: .atomic)
      record["asset"] = CKAsset(fileURL: url)
    }
    return record
  }
  func assetURL(_ name: String) throws -> URL {
    guard name.hasPrefix("u1-"), name.count == 67, name.dropFirst(3).allSatisfy({ $0.isHexDigit })
    else { throw CocoaError(.fileReadCorruptFile) }
    let directory = try Storage.directory(domain.rawValue).appending(path: "SyncStaging")
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return directory.appending(path: name)
  }
  func decode(_ record: CKRecord) throws -> Storage.Packet {
    let packet = try Self.packet(record)
    // The legacy transport is used only by isolated compatibility fixtures.
    if Self.secure && !Kind.isTest && ProcessInfo.processInfo.environment["HARU_TEST_DIR"] == nil {
      throw CocoaError(.fileReadNoPermission)
    }
    guard packet.payload.starts(with: LibraryProtection.magic) || packet.payload.starts(with: LibraryProtection.cloudMagic) else { return packet }
    guard let key = try LibraryProtection.current(domain) else {
      throw LibraryProtection.Failure(
        "Enter the " + domain.rawValue + " recovery key and restart to sync.")
    }
    return try Storage.Packet(
      name: packet.name, payload: key.openCloud(packet.payload, name: packet.name))
  }
  static func packet(_ record: CKRecord) throws -> Storage.Packet {
    guard record.recordType == recordType, record.recordID.zoneID == zone else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let name = record.recordID.recordName
    if let data = record["payload"] as? Data { return .init(name: name, payload: data) }
    if let url = (record["asset"] as? CKAsset)?.fileURL {
      return .init(name: name, payload: try Data(contentsOf: url))
    }
    throw CocoaError(.fileReadCorruptFile)
  }
}
