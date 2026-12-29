import CryptoKit
import Foundation
import Security

// Each extension only receives access to its own staging directory. The host
// commits a reviewed draft through normal Rust capture before removing the file.
struct SharedCapture: Codable, Equatable {
  var text: String
  var source: String = ""
  var files: [String: Data] = [:]
}
struct ShareInbox {
  let directory: URL
  private var group: String?
  private var fixtureKey: SymmetricKey?
  init(root: URL, key: SymmetricKey) {
    self.init(root: root)
    fixtureKey = key
  }
  init(root: URL) { directory = root.appendingPathComponent("Inbox", isDirectory: true) }
  init?(app: String) {
    guard ["Journal", "Notes", "Tasks"].contains(app),
      let root = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: "group.haru.capture." + app.lowercased())
    else { return nil }
    self.init(root: root)
    group = "group.haru.capture." + app.lowercased()
  }
  func enqueue(_ text: String, id: UUID = UUID()) throws {
    try enqueue(SharedCapture(text: text), id: id)
  }
  func enqueue(_ capture: SharedCapture, id: UUID) throws {
    guard
      !capture.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || !capture.files.isEmpty,
      capture.text.utf8.count <= 1_048_576, capture.files.count <= 10,
      capture.files.values.reduce(0, { $0 + $1.count }) <= 32 * 1024 * 1024
    else { throw CocoaError(.fileWriteInvalidFileName) }
    var bytes = Data(capture.text.utf8)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let secret = try group.map { try Self.key($0) } ?? fixtureKey
    let url = directory.appendingPathComponent(id.uuidString + (secret == nil ? ".txt" : ".sealed"))
    if let secret {
      bytes = try PropertyListEncoder().encode(capture)
      guard
        let sealed = try AES.GCM.seal(
          bytes, using: secret, authenticating: Data(id.uuidString.utf8)
        ).combined
      else { throw CocoaError(.fileWriteUnknown) }
      bytes = sealed
    }
    #if os(iOS)
      try bytes.write(to: url, options: [.atomic, .completeFileProtection])
    #else
      try bytes.write(to: url, options: .atomic)
    #endif
  }
  // The extension key has no access to the app's library key.
  static func key(_ group: String) throws -> SymmetricKey {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "dev.ianpark.haru.capture",
      kSecAttrAccount as String: group,
      kSecAttrAccessGroup as String: group,
      kSecUseDataProtectionKeychain as String: true,
    ]
    func readKey() throws -> SymmetricKey? {
      var read = query
      read[kSecReturnData as String] = true
      var result: CFTypeRef?
      let status = SecItemCopyMatching(read as CFDictionary, &result)
      if status == errSecItemNotFound { return nil }
      guard status == errSecSuccess, let data = result as? Data, data.count == 32 else {
        throw CocoaError(.fileReadNoPermission)
      }
      return SymmetricKey(data: data)
    }
    if let existing = try readKey() { return existing }
    var add = query
    add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    add[kSecValueData as String] = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    let status = SecItemAdd(add as CFDictionary, nil)
    guard status == errSecSuccess || status == errSecDuplicateItem, let stored = try readKey()
    else { throw CocoaError(.fileWriteNoPermission) }
    return stored
  }
  func read(_ url: URL) throws -> SharedCapture {
    if url.pathExtension == "txt" {
      return SharedCapture(text: try String(contentsOf: url, encoding: .utf8))
    }
    guard let secret = try group.map({ try Self.key($0) }) ?? fixtureKey else {
      throw CocoaError(.fileReadNoPermission)
    }
    let id = url.deletingPathExtension().lastPathComponent
    let data = try AES.GCM.open(
      AES.GCM.SealedBox(combined: Data(contentsOf: url)), using: secret,
      authenticating: Data(id.utf8))
    return try PropertyListDecoder().decode(SharedCapture.self, from: data)
  }
  func pending() throws -> [URL] {
    guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
    ).filter {
      ["txt", "sealed"].contains($0.pathExtension)
        && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil
    }.sorted { $0.path < $1.path }
  }
}
