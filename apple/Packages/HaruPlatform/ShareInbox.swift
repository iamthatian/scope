import Foundation
import CryptoKit
import Security

// Each extension only receives access to its own staging directory. The host
// commits a reviewed draft through normal Rust capture before removing the file.
struct ShareInbox {
  let directory: URL
  private let group: String?
  private let fixtureKey: SymmetricKey?
  init(root: URL, key: SymmetricKey) {
    group = nil
    fixtureKey = key
    directory = root.appendingPathComponent("Inbox", isDirectory: true) }
  init?(app: String) {
    guard ["Journal", "Notes", "Tasks"].contains(app),
      let root = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: "group.haru.capture." + app.lowercased())
    else { return nil }
    group = "group.haru.capture." + app.lowercased()
    fixtureKey = nil
    directory = root.appendingPathComponent("Inbox", isDirectory: true)
  }
  private func key(create: Bool) throws -> SymmetricKey {
    if let fixtureKey { return fixtureKey }
    guard let group else { throw CocoaError(.fileReadNoPermission) }
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecUseDataProtectionKeychain as String: true,
      kSecAttrAccessGroup as String: group,
      kSecAttrService as String: "dev.ianpark.haru.drafts.v1",
      kSecAttrAccount as String: group
    ]
    var lookup = query
    lookup[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(lookup as CFDictionary, &result)
    if create && status == errSecItemNotFound {
      var add = query
      add[kSecValueData as String] = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
      add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      let saved = SecItemAdd(add as CFDictionary, nil)
      guard saved == errSecSuccess || saved == errSecDuplicateItem else { throw CocoaError(.fileWriteNoPermission) }
      return try key(create: false)
    }
    guard status == errSecSuccess, let bytes = result as? Data, bytes.count == 32 else {
      throw CocoaError(.fileReadNoPermission)
    }
    return SymmetricKey(data: bytes)
  }
  private func aad(_ url: URL) -> Data { Data(("HaruDraft/1/" + url.lastPathComponent).utf8) }
  func read(_ url: URL) throws -> String {
    let file = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
    guard file.isRegularFile == true, file.isSymbolicLink != true,
      (file.fileSize ?? Int.max) <= 1024 * 1024 + 28 else { throw CocoaError(.fileReadCorruptFile) }
    let bytes = try Data(contentsOf: url)
    let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: key(create: false), authenticating: aad(url))
    guard let text = String(data: clear, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
    return text
  }
  func enqueue(_ text: String) throws {
    let bytes = Data(text.utf8)
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, bytes.count <= 1024 * 1024
    else { throw CocoaError(.fileWriteInvalidFileName) }
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let url = directory.appendingPathComponent(UUID().uuidString + ".draft")
    guard let protected = try AES.GCM.seal(bytes, using: key(create: true), authenticating: aad(url)).combined
    else { throw CocoaError(.fileWriteUnknown) }
    #if os(iOS)
      try protected.write(to: url, options: [.atomic, .completeFileProtection])
    #else
      try protected.write(to: url, options: .atomic)
    #endif
  }
  func pending() throws -> [URL] {
    guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
    ).filter {
      ["txt", "draft"].contains($0.pathExtension)
        && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil
    }.sorted { $0.path < $1.path }
  }
}
