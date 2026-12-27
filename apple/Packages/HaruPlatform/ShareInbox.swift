import CryptoKit
import Foundation
import Security

// Each extension only receives access to its own staging directory. The host
// commits a reviewed draft through normal Rust capture before removing the file.
struct ShareInbox {
  let directory: URL
  private var group: String?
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
    var bytes = Data(text.utf8)
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, bytes.count <= 1024 * 1024
    else { throw CocoaError(.fileWriteInvalidFileName) }
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let url = directory.appendingPathComponent(id.uuidString + (group == nil ? ".txt" : ".sealed"))
    if let group {
      guard
        let sealed = try AES.GCM.seal(
          bytes, using: key(group), authenticating: Data(id.uuidString.utf8)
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
  private func key(_ group: String) throws -> SymmetricKey {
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
  func read(_ url: URL) throws -> String {
    if url.pathExtension == "txt" { return try String(contentsOf: url, encoding: .utf8) }
    guard let group else { throw CocoaError(.fileReadNoPermission) }
    let id = url.deletingPathExtension().lastPathComponent
    let data = try AES.GCM.open(
      AES.GCM.SealedBox(combined: Data(contentsOf: url)), using: key(group),
      authenticating: Data(id.utf8))
    return String(decoding: data, as: UTF8.self)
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
