import CryptoKit
import Foundation

struct EpochKeys: Codable, Sendable {
  var keys: [UInt64: Data]
  func crypt(_ seal: Bool, packet: Storage.Packet, session: SecuritySession) throws -> Data {
    let epoch: UInt64
    if seal {
      epoch = session.manifest.policy.epoch
    } else {
      let prefix = LibraryProtection.v3.count + 3
      guard packet.payload.starts(with: LibraryProtection.v3), packet.payload.count >= prefix + 8
      else { throw CocoaError(.fileReadCorruptFile) }
      epoch = packet.payload.dropFirst(prefix).prefix(8).reduce(UInt64(0)) {
        ($0 << 8) | UInt64($1)
      }
    }
    guard let key = keys[epoch], epoch <= session.manifest.policy.epoch else {
      throw LibraryProtection.Failure("This update requires another sync key generation.")
    }
    return try session.local.envelope(
      seal, packet.payload, purpose: "cloud", name: packet.name,
      library: session.manifest.library, epoch: epoch, key: key)
  }
}

struct SecurityManifest: Codable, Sendable {
  struct FormatPolicy: Codable, Equatable, Sendable {
    var formatEpoch: UInt32 = 3
    var minReader: UInt32 = 3
    var minWriter: UInt32 = 3

    static let currentReaderCapability: UInt32 = 3
    static let currentWriterCapability: UInt32 = 3

    var canReadLocally: Bool { formatEpoch <= Self.currentReaderCapability && minReader <= Self.currentReaderCapability }
    var canWriteLocally: Bool { minWriter <= Self.currentWriterCapability }
  }
  struct Policy: Codable, Equatable, Sendable {
    var generation: UInt64 = 1
    var epoch: UInt64 = 1
    var suite = 1
    var reader = 3
    var writer = 3
    var phase = 0
    var format: FormatPolicy? = nil
    func json() throws -> String { String(decoding: try JSONEncoder().encode(self), as: UTF8.self) }
  }
  struct Recipient: Codable, Sendable {
    let device: Data
    let encapsulation: Data
    let wrapped: Data
  }
  var policy: Policy
  let library: Data
  let owner: Data
  let account: String
  let domain: Kind
  // Automatic iCloud enrollment ends permanently on the first rotation.
  var initial: Data?
  var recovery: Data
  var recipients: [Recipient]
  struct Signed: Codable {
    let body: Data
    let signature: Data
  }
  struct Pin: Codable {
    let owner: Data
    let library: Data
    let policy: Policy
    let digest: Data
  }
  func validate(_ pin: Pin?, digest: Data, write: Bool) throws {
    if let format = policy.format {
      if !format.canReadLocally {
        throw LibraryProtection.Failure(
          "This library uses a newer document format. Update Haru to continue syncing.")
      }
      if write && !format.canWriteLocally {
        throw LibraryProtection.Failure(
          "This library requires a newer version of Haru to publish changes. Your local edits are preserved on this device.")
      }
    }
    guard library.count == 32, (initial != nil) == (policy.epoch == 1),
      try haruPolicy(current: policy.json(), previous: pin?.policy.json() ?? "", write: write),
      pin.map({
        $0.owner == owner && $0.library == library
          && ($0.policy.generation != policy.generation || $0.digest == digest)
      }) ?? true
    else {
      throw LibraryProtection.Failure(
        "Sync policy changed or is unsupported. Update Haru before syncing.")
    }
  }
}

struct SecuritySession: Sendable {
  let local: LibraryProtection
  let manifest: SecurityManifest
  let keys: EpochKeys
  let canManage: Bool
  let pin: SecurityManifest.Pin
  static func signing(_ key: LibraryProtection) throws -> Curve25519.Signing.PrivateKey {
    try Curve25519.Signing.PrivateKey(rawRepresentation: key.scoped("manifest-signing"))
  }
  static func create(_ local: LibraryProtection, account: String) throws -> Data {
    let owner = try signing(local).publicKey.rawRepresentation
    let library = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    let keys = EpochKeys(keys: [1: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }])
    let manifest = SecurityManifest(
      policy: .init(format: .init()), library: library, owner: owner,
      account: account, domain: local.domain, initial: nil, recovery: Data(), recipients: [])
    return try encode(manifest, keys: keys, owner: local, devices: [])
  }
  static func encode(
    _ input: SecurityManifest, keys: EpochKeys, owner: LibraryProtection,
    devices: [Data]
  ) throws -> Data {
    var m = input
    let signer = try signing(owner)
    guard signer.publicKey.rawRepresentation == m.owner else {
      throw CocoaError(.fileWriteNoPermission)
    }
    let encoder = JSONEncoder()
    let bytes = try encoder.encode(keys)
    m.initial = m.policy.epoch == 1 ? bytes : nil
    m.recovery = try owner.envelope(
      true, bytes, purpose: "keyring", name: "owner",
      library: m.library, epoch: m.policy.epoch)
    m.recipients = []
    if !devices.isEmpty {
      guard #available(iOS 26, macOS 26, *) else { throw CocoaError(.featureUnsupported) }
      for device in devices {
        let pk = try XWingMLKEM768X25519.PublicKey(rawRepresentation: device)
        var sender = try HPKE.Sender(
          recipientKey: pk,
          ciphersuite: .XWingMLKEM768X25519_SHA256_AES_GCM_256, info: m.library)
        let wrapped = try sender.seal(bytes, authenticating: device)
        m.recipients.append(
          .init(device: device, encapsulation: sender.encapsulatedKey, wrapped: wrapped))
      }
    }
    return try signManifest(m, owner: owner)
  }
  private static func signManifest(_ m: SecurityManifest, owner: LibraryProtection) throws -> Data {
    let encoder = JSONEncoder()
    let signer = try signing(owner)
    guard signer.publicKey.rawRepresentation == m.owner else { throw CocoaError(.fileWriteNoPermission) }
    let bootstrap = try owner.bootstrap()
    let id = Data(SHA256.hash(data: bootstrap))
    let body = try encoder.encode(m)
    let signed = try encoder.encode(
      SecurityManifest.Signed(body: body, signature: signer.signature(for: body)))
    let wire =
      try id
      + owner.envelope(
        true, signed, purpose: "manifest", name: m.account,
        library: id, key: bootstrap)
    guard wire.count < 700_000 else { throw CocoaError(.fileWriteOutOfSpace) }
    return wire
  }
  @available(iOS 26, macOS 26, *)
  static func device(_ local: LibraryProtection) throws -> XWingMLKEM768X25519.PrivateKey {
    try XWingMLKEM768X25519.PrivateKey(seedRepresentation: local.scoped("xwing"), publicKey: nil)
  }
  static func open(
    _ wire: Data, local: LibraryProtection, account: String,
    previous: SecurityManifest.Pin?, recovery: LibraryProtection? = nil,
    write: Bool = true, bootstrapKey: Data? = nil
  ) throws -> Self {
    let id = Data(wire.prefix(32))
    let bootstrap = try bootstrapKey ?? local.bootstrap(id)
    guard Data(SHA256.hash(data: bootstrap)) == id else { throw CocoaError(.fileReadCorruptFile) }
    let clear = try local.envelope(
      false, Data(wire.dropFirst(32)), purpose: "manifest",
      name: account, library: id, key: bootstrap)
    let decoder = JSONDecoder()
    let signed = try decoder.decode(SecurityManifest.Signed.self, from: clear)
    let m = try decoder.decode(SecurityManifest.self, from: signed.body)
    guard m.account == account, m.domain == local.domain,
      try Curve25519.Signing.PublicKey(rawRepresentation: m.owner)
        .isValidSignature(signed.signature, for: signed.body)
    else { throw CocoaError(.fileReadCorruptFile) }
    let digest = Data(SHA256.hash(data: signed.body))
    try m.validate(previous, digest: digest, write: write)
    let admin = recovery ?? local
    let owner = try signing(admin).publicKey.rawRepresentation == m.owner
    let bytes: Data
    if owner {
      bytes = try admin.envelope(
        false, m.recovery, purpose: "keyring", name: "owner",
        library: m.library, epoch: m.policy.epoch)
    } else if let first = m.initial {
      bytes = first
    } else {
      guard #available(iOS 26, macOS 26, *) else { throw CocoaError(.featureUnsupported) }
      let sk = try device(local)
      guard let share = m.recipients.first(where: { $0.device == sk.publicKey.rawRepresentation })
      else {
        throw LibraryProtection.Failure(
          "Ask the library owner to authorize this device. Local edits are preserved.")
      }
      var recipient = try HPKE.Recipient(
        privateKey: sk, ciphersuite: .XWingMLKEM768X25519_SHA256_AES_GCM_256,
        info: m.library, encapsulatedKey: share.encapsulation)
      bytes = try recipient.open(share.wrapped, authenticating: share.device)
    }
    let keys = try decoder.decode(EpochKeys.self, from: bytes)
    guard keys.keys[m.policy.epoch]?.count == 32, keys.keys.values.allSatisfy({ $0.count == 32 })
    else { throw CocoaError(.fileReadCorruptFile) }
    return Self(
      local: local, manifest: m, keys: keys, canManage: owner,
      pin: .init(owner: m.owner, library: m.library, policy: m.policy, digest: digest))
  }
  /// Change only the signed document format. Retain the key generation,
  /// recipients, recovery data and phase exactly as enrolled.
  func upgradeDocumentFormat(owner: LibraryProtection) throws -> Data {
    guard canManage, manifest.policy.generation < UInt64.max else {
      throw LibraryProtection.Failure("The library owner must upgrade Haru before this device can sync changes. Local edits are preserved.")
    }
    var next = manifest
    next.policy.generation += 1
    next.policy.format = .init()
    try next.validate(pin, digest: pin.digest, write: true)
    return try Self.signManifest(next, owner: owner)
  }

  func change(
    owner: LibraryProtection, devices: [Data], rotate: Bool, phase: Int? = nil,
    retire: Bool = false
  ) throws -> Data {
    guard canManage, devices.count <= 64, Set(devices).count == devices.count else {
      throw CocoaError(.fileWriteNoPermission)
    }
    var m = manifest
    var ring = keys
    let removed = !Set(m.recipients.map(\.device)).isSubset(of: Set(devices))
    guard
      let next = try haruAdvancePolicy(
        current: m.policy.json(), rotate: rotate,
        removed: removed, verified: retire, close: phase == 2 && !retire)
    else { throw CocoaError(.fileWriteNoPermission) }
    m.policy = try JSONDecoder().decode(SecurityManifest.Policy.self, from: Data(next.utf8))
    if rotate {
      ring.keys[m.policy.epoch] = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }
    if retire { ring.keys = ring.keys.filter { $0.key == m.policy.epoch } }
    return try Self.encode(m, keys: ring, owner: owner, devices: devices)
  }
}
