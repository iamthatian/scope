#if JOURNAL
  import CommonCrypto
  import CryptoKit
  import Foundation
  import Security

  // Version 1: magic, 16-byte salt, CryptoKit combined nonce / ciphertext / tag.
  // There is no persisted plaintext or stored passphrase.
  enum PrivateText {
    static let header = Data("HARU-PRIVATE-1".utf8)
    private static func key(_ password: String, _ salt: [UInt8]) throws -> SymmetricKey {
      var bytes = [UInt8](repeating: 0, count: 32)
      defer { _ = bytes.withUnsafeMutableBytes { memset_s($0.baseAddress!, $0.count, 0, $0.count) } }
      let status = password.withCString { ptr in
        CCKeyDerivationPBKDF(
          CCPBKDFAlgorithm(kCCPBKDF2), ptr, password.utf8.count, salt, salt.count,
          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &bytes, 32)
      }
      guard status == kCCSuccess else { throw CocoaError(.fileWriteUnknown) }
      return SymmetricKey(data: bytes)
    }
    static func seal(_ text: String, password: String) throws -> Data {
      guard password.count >= 12, !text.isEmpty, text.utf8.count <= 1024 * 1024 else {
        throw CocoaError(.fileWriteInvalidFileName)
      }
      var salt = [UInt8](repeating: 0, count: 16)
      guard SecRandomCopyBytes(kSecRandomDefault, 16, &salt) == errSecSuccess else {
        throw CocoaError(.fileWriteUnknown)
      }
      let prefix = header + Data(salt)
      guard
        let box = try AES.GCM.seal(
          Data(text.utf8), using: key(password, salt), authenticating: prefix
        ).combined
      else { throw CocoaError(.fileWriteUnknown) }
      return prefix + box
    }
    static func open(_ bytes: Data, password: String) throws -> String {
      let n = header.count + 16
      guard bytes.starts(with: header), bytes.count > n + 28, bytes.count <= n + 28 + 1024 * 1024
      else { throw CocoaError(.fileReadCorruptFile) }
      let prefix = bytes.prefix(n)
      let box = try AES.GCM.SealedBox(combined: bytes.dropFirst(n))
      let clear = try AES.GCM.open(
        box, using: key(password, Array(prefix.suffix(16))), authenticating: prefix)
      guard let text = String(data: clear, encoding: .utf8) else {
        throw CocoaError(.fileReadCorruptFile)
      }
      return text
    }
  }
#endif
