import CryptoKit
import Foundation
import Security

// A separate random key per library. Never put it into a Codable request,
// UserDefaults, an app group file, a CloudKit field or diagnostic output.
struct LibraryProtection: Sendable {
  let domain: Kind
  private let secret: SymmetricKey
  static let magic = Data("HARU-SEALED-1".utf8)
  init(_ domain: Kind, raw: Data) throws {
    guard raw.count == 32 else { throw Failure("Expected a 32-byte recovery key.") }
    self.domain = domain
    secret = SymmetricKey(data: raw)
  }
  struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }
  struct PendingSyncKey: LocalizedError {
    var errorDescription: String? {
      "Waiting for iCloud Keychain. You can also enter the sending device’s recovery key in Settings."
    }
  }
  private func derive(_ purpose: String) -> SymmetricKey {
    HKDF<SHA256>.deriveKey(
      inputKeyMaterial: secret, info: Data("Haru/1/\(domain.rawValue)/\(purpose)".utf8),
      outputByteCount: 32)
  }
  var databaseKey: Data { derive("database").withUnsafeBytes { Data($0) } }
  var identifier: Data { Data(SHA256.hash(data: databaseKey)) }
  var recovery: String {
    "Haru1-" + domain.rawValue + "-"
      + (secret.withUnsafeBytes { Data($0) } + identifier.prefix(6)).base64EncodedString()
  }
  init(_ kind: Kind, recovery: String) throws {
    let code = recovery.trimmingCharacters(in: .whitespacesAndNewlines)
    guard
      let data = Data(
        base64Encoded: String(code.dropFirst(("Haru1-" + kind.rawValue + "-").count))),
      data.count == 38
    else { throw Failure("Enter the complete recovery key.") }
    try self.init(kind, raw: Data(data.prefix(32)))
    guard self.recovery == code else {
      throw Failure("Invalid recovery key for " + kind.rawValue + ".")
    }
  }
  static func generate(_ kind: Kind) throws -> Self {
    try Self(kind, raw: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
  }
  func seal(_ data: Data, purpose: String, name: String) throws -> Data {
    try Self.seal(data, using: derive(purpose), name: name)
  }
  private static func seal(_ data: Data, using key: SymmetricKey, name: String) throws -> Data {
    let aad = Self.magic + Data(name.utf8)
    let box = try AES.GCM.seal(data, using: key, authenticating: aad)
    guard let combined = box.combined else { throw CocoaError(.fileWriteUnknown) }
    return Self.magic + combined
  }
  func open(_ data: Data, purpose: String, name: String) throws -> Data {
    try Self.open(data, using: derive(purpose), name: name)
  }
  private static func open(_ data: Data, using key: SymmetricKey, name: String) throws -> Data {
    guard data.starts(with: Self.magic) else { throw CocoaError(.fileReadCorruptFile) }
    return try AES.GCM.open(
      AES.GCM.SealedBox(combined: data.dropFirst(Self.magic.count)), using: key,
      authenticating: Self.magic + Data(name.utf8))
  }

  private static func marker(_ kind: Kind) throws -> URL {
    try Storage.directory(kind.rawValue).appending(path: "protection-v1")
  }
  private static func query(_ kind: Kind, _ id: Data) -> [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecUseDataProtectionKeychain as String: true,
      kSecAttrService as String: "dev.ianpark.haru.vault." + kind.rawValue,
      kSecAttrAccount as String: id.base64EncodedString(),
    ]
    #if HARU_APP_GROUPS
      if kind != .journal {
        query[kSecAttrAccessGroup as String] = "group.haru." + kind.rawValue.lowercased()
      }
    #endif
    return query
  }
  private final class Keys: @unchecked Sendable {
    let lock = NSLock()
    var local = [URL: LibraryProtection]()
    var published = Set<Data>()

  }
  private static let cache = Keys()

  private static func read(_ query: [String: Any]) throws -> Data? {
    var lookup = query
    lookup[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(lookup as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let bytes = result as? Data else {
      throw Failure("Unlock the device to access the library. Keychain code \(status).")
    }
    return bytes
  }
  private static func save(_ data: Data, query: [String: Any], sync: Bool = false) throws {
    var add = query
    add[kSecValueData as String] = data
    add[kSecAttrAccessible as String] = sync ? kSecAttrAccessibleAfterFirstUnlock
      : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let status = SecItemAdd(add as CFDictionary, nil)
    guard status == errSecSuccess || status == errSecDuplicateItem else {
      throw Failure("Could not save the key in Keychain (\(status)).")
    }
    guard try read(query) == data else { throw Failure("Could not verify the saved key.") }
  }

  // A missing marker means first use. An existing marker whose key cannot be
  // loaded must never cause a new key or plaintext library to be created.
  static func resolve(_ kind: Kind, at url: URL, load: (Data) throws -> Data?,
                      store: (Data, Data) throws -> Void) throws -> Self {
    func markerID() throws -> Data? {
      do { return try Data(contentsOf: url) }
      catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }
    if try markerID() == nil {
      let candidate = try generate(kind)
      try store(candidate.identifier, candidate.secret.withUnsafeBytes { Data($0) })
      guard try load(candidate.identifier) == candidate.secret.withUnsafeBytes({ Data($0) })
      else { throw Failure("Could not verify the new library key.") }
      // Publish only after a successful read-back. Concurrent creators use the winner.
      let stage = url.deletingLastPathComponent().appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: stage) }
      try candidate.identifier.write(to: stage, options: .atomic)
      do { try FileManager.default.linkItem(at: stage, to: url) }
      catch let error as CocoaError where error.code == .fileWriteFileExists {}
    }
    guard let id = try markerID(), id.count == 32 else { throw Failure("Damaged library protection marker.") }
    guard let raw = try load(id) else {
      throw Failure("Restore the \(kind.rawValue) recovery key in Settings.")
    }
    let key = try Self(kind, raw: raw)
    guard key.identifier == id else { throw Failure("Incorrect library key.") }
    return key
  }

  static func current(_ kind: Kind, captureInbox:Bool = false) throws -> Self? {
    #if HARU_LIVE_TEST
      if Live.legacy { return nil }
    #elseif !HARU_CIPHER_TEST
      // Only disposable fixture directories run the plaintext compatibility suite.
      if Kind.isTest || Storage.benchmarkRoot != nil || ProcessInfo.processInfo.environment["HARU_TEST_DIR"] != nil { return nil }
    #endif
    let url = try captureInbox ? Storage.directory("Integration").appending(path:"capture-key-v1") : marker(kind)
    func vault(_ id:Data)->[String:Any] {
      var q=query(kind,id)
      if captureInbox {
        q[kSecAttrService as String]="dev.ianpark.haru.inbox"
        #if HARU_APP_GROUPS
        q[kSecAttrAccessGroup as String]="group.haru.integration"
        #endif
      }
      return q
    }
    return try cache.lock.withLock {
      if let key = cache.local[url] { return key }
      #if HARU_CIPHER_TEST
        guard url.path.contains("/haru-devices.") else { throw CocoaError(.fileReadNoPermission) }
        let key = try resolve(kind, at: url, load: { id in
          try Data(contentsOf: url.deletingLastPathComponent().appending(path: id.hex))
        }, store: { id, data in
          try data.write(to: url.deletingLastPathComponent().appending(path: id.hex), options: .withoutOverwriting)
        })
      #else
        let key = try resolve(kind, at: url, load: { try read(vault($0)) },
          store: { try save($1, query: vault($0)) })
      #endif
      cache.local[url] = key
      return key
    }
  }

  #if os(macOS) && HARU_APP_GROUPS && !HARU_LIVE_TEST
  static func verifyKeychain(_ kind: Kind) throws {
    let sample = try generate(kind)
    var probe = query(kind, sample.identifier)
    probe[kSecAttrService as String] = "dev.ianpark.haru.probe." + UUID().uuidString
    defer { SecItemDelete(probe as CFDictionary) }
    try save(sample.databaseKey, query: probe)
  }
  #endif

  func restore() throws {
    let url = try Self.marker(domain)
    guard try Data(contentsOf: url) == identifier else {
      throw Failure("The recovery key does not match this library.")
    }
    try Self.save(secret.withUnsafeBytes { Data($0) }, query: Self.query(domain, identifier))
  }

  // Devices can both start offline. Each uses its own local key. Only the
  // purpose-specific sync key travels via iCloud Keychain, addressed by digest.
  private var cloudBytes: Data { derive("cloud").withUnsafeBytes { Data($0) } }
  static let cloudMagic = Data("HARU-SEALED-2".utf8)
  private func cloudQuery(_ id: Data) -> [String: Any] {
    var query = Self.query(domain, id)
    query.removeValue(forKey: kSecAttrAccessGroup as String)
    query[kSecAttrService as String] = "dev.ianpark.haru.sync." + domain.rawValue
    query[kSecAttrSynchronizable as String] = true
    return query
  }
  #if HARU_LIVE_TEST || (os(iOS) && DEBUG && HARU_APP_GROUPS)
  static func fixtureKey(_ domain: Kind) throws -> Self? {
    #if os(iOS)
    guard Live.active else { throw CocoaError(.fileReadNoPermission) }
    #endif
    let url = try marker(domain)
    guard url.pathComponents.contains("HaruLiveTests"), url.pathComponents.contains(Live.run)
    else { throw CocoaError(.fileReadNoPermission) }
    return FileManager.default.fileExists(atPath: url.path) ? try current(domain) : nil
  }
  func removeFixtureKeys() throws {
    guard try Self.fixtureKey(domain)?.identifier == identifier else { throw CocoaError(.fileReadNoPermission) }
    let pins = pinQuery("fixture-" + Live.run)
    for lookup in [pins, cloudQuery(Data(SHA256.hash(data: cloudBytes))), Self.query(domain, identifier)] {
      let result = SecItemDelete(lookup as CFDictionary)
      guard result == errSecSuccess || result == errSecItemNotFound else {
        throw Failure("Could not remove temporary Keychain item (\(result)).")
      }
    }
  }
  #endif
  func publish() throws {
    let bytes = cloudBytes
    let id = Data(SHA256.hash(data: bytes))
    try Self.cache.lock.withLock {
      if Self.cache.published.contains(id) { return }
      #if HARU_CIPHER_TEST
        let root = try Self.marker(domain).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard root.path.contains("/haru-devices.") else { throw CocoaError(.fileReadNoPermission) }
        try bytes.write(to: root.appending(path: id.hex), options: .atomic)
      #else
        try Self.save(bytes, query: cloudQuery(id), sync: true)
      #endif
      Self.cache.published.insert(id)
    }
  }
  func sealCloud(_ bytes: Data, name: String) throws -> Data {
    try publish()
    let id = Data(SHA256.hash(data: cloudBytes))
    return try Self.cloudMagic + id + seal(bytes, purpose: "cloud", name: name)
  }
  func openCloud(_ bytes: Data, name: String) throws -> Data {
    if bytes.starts(with: Self.magic) { return try open(bytes, purpose: "cloud", name: name) }
    let rest = bytes.dropFirst(Self.cloudMagic.count)
    guard bytes.starts(with: Self.cloudMagic), rest.count > 32 else { throw CocoaError(.fileReadCorruptFile) }
    let id = Data(rest.prefix(32))
    let key: Data?
    if id == Data(SHA256.hash(data: cloudBytes)) {
      key = cloudBytes
    } else {
      #if HARU_CIPHER_TEST
        let root = try Self.marker(domain).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        key = try? Data(contentsOf: root.appending(path: id.hex))
      #else
        key = try Self.read(cloudQuery(id))
      #endif
    }
    guard let key else { throw PendingSyncKey() }
    guard Data(SHA256.hash(data: key)) == id else { throw CocoaError(.fileReadCorruptFile) }
    return try Self.open(Data(rest.dropFirst(32)), using: SymmetricKey(data: key), name: name)
  }
}
#if HARU_CIPHER_TEST
private extension Data {
  var hex: String { map { String(format: "%02x", $0) }.joined() }
}
#endif

extension LibraryProtection {
  static let v3 = Data("HARU-SEALED-3".utf8)
  func scoped(_ purpose: String) -> Data {
    derive("v3/" + purpose).withUnsafeBytes { Data($0) }
  }
  func envelope(_ seal: Bool, _ bytes: Data, purpose: String, name: String,
                library: Data? = nil, epoch: UInt64 = 1, key: Data? = nil) throws -> Data {
    guard let result = haruEnvelope(seal: seal, domain: domain.rawValue, purpose: purpose,
      library: library ?? identifier, epoch: epoch, name: name, key: key ?? scoped(purpose),
      bytes: bytes) else {
      throw Failure("Unsupported or damaged encrypted data, or a different recovery key.")
    }
    return result
  }
  // The bootstrap key is the only group credential published automatically.
  // Never publish rotated keys through the synchronizable Keychain.
  func bootstrap(_ id: Data? = nil) throws -> Data {
    if let id {
      guard let bytes = try Self.read(cloudQuery(id)) else { throw PendingSyncKey() }
      guard bytes.count == 32, Data(SHA256.hash(data: bytes)) == id else {
        throw CocoaError(.fileReadCorruptFile)
      }
      return bytes
    }
    try publish()
    return cloudBytes
  }
}

extension LibraryProtection {
  private func pinQuery(_ account: String) -> [String: Any] {
    #if HARU_LIVE_TEST
      let pinAccount = "fixture-" + Live.run
    #elseif os(iOS) && DEBUG && HARU_APP_GROUPS
      let pinAccount = Live.active ? "fixture-" + Live.run : account
    #else
      let pinAccount = account
    #endif
    var query = Self.query(domain, Data(SHA256.hash(data: Data(pinAccount.utf8) + identifier)))
    query[kSecAttrService as String] = "dev.ianpark.haru.pin." + domain.rawValue
    return query
  }
  func pinned(_ account: String) throws -> SecurityManifest.Pin? {
    try Self.read(pinQuery(account)).map {
      try JSONDecoder().decode(SecurityManifest.Pin.self, from: $0)
    }
  }
  func pin(_ session: SecuritySession) throws {
    let account = session.manifest.account
    try Self.cache.lock.withLock {
      let old = try pinned(account)
      try session.manifest.validate(old, digest: session.pin.digest, write: false)
      guard old?.digest != session.pin.digest else { return }
      let data = try JSONEncoder().encode(session.pin)
      let query = pinQuery(account)
      if old == nil { try Self.save(data, query: query) }
      else {
        guard SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess
          else { throw Failure("Unable to persist sync security policy.") }
      }
    }
  }
}

extension LibraryProtection {
  private var authorityQuery: [String: Any] {
    var query = Self.query(domain, identifier)
    query[kSecAttrService as String] = "dev.ianpark.haru.authority." + domain.rawValue
    return query
  }
  func saveAuthority(_ owner: LibraryProtection) throws {
    guard domain == owner.domain else { throw CocoaError(.fileWriteNoPermission) }
    try Self.save(owner.secret.withUnsafeBytes { Data($0) }, query: authorityQuery)
  }
  func authority() throws -> Self {
    guard let bytes = try Self.read(authorityQuery) else { return self }
    return try Self(domain, raw: bytes)
  }
}

extension LibraryProtection {
  private static let indexLock = NSLock()
  private static let registered = Keys()
  static func protectIndex(_ path: String) throws {
    let id = Data(SHA256.hash(data: Data(path.utf8)))
    try indexLock.withLock {
      if registered.published.contains(id) { return }
      var query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecUseDataProtectionKeychain as String: true,
        kSecAttrAccount as String: "backlinks",
        kSecAttrService as String: "dev.ianpark.haru.index.v1"
      ]
      #if HARU_APP_GROUPS
      query[kSecAttrAccessGroup as String] = "group.haru.integration"
      #endif
      if try read(query) == nil {
        let bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        do { try save(bytes, query: query) }
        catch { guard try read(query) != nil else { throw error } }
      }
      guard let bytes = try read(query), haruRegisterIndex(path: path, key: bytes)
      else { throw Failure("Unable to protect the backlink index.") }
      registered.published.insert(id)
    }
  }
}
