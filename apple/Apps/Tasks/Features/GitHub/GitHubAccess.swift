#if TASKS
  import Foundation
  import Security

  // Device-local, per repository. No secrets in Loro, command arguments or defaults.
  enum GitHubAccess {
    static func query(_ repository: String) -> [String: Any] {
      [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "dev.ianpark.haru.tasks.github",
        kSecAttrAccount as String: repository.lowercased(),
        kSecUseDataProtectionKeychain as String: true,
      ]
    }
    static func token(_ repository: String) throws -> String? {
      var q = query(repository)
      q[kSecReturnData as String] = true
      var value: CFTypeRef?
      let result = SecItemCopyMatching(q as CFDictionary, &value)
      if result == errSecItemNotFound { return nil }
      guard result == errSecSuccess, let data = value as? Data,
        let text = String(data: data, encoding: .utf8)
      else {
        throw Failure(String(localized: "Keychain unavailable. Unlock this device and try again."))
      }
      return text
    }
    static func set(_ token: String?, for repository: String) throws {
      var q = query(repository)
      guard let token else {
        let status = SecItemDelete(q as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
          throw Failure(String(localized: "Couldn’t remove GitHub access."))
        }
        return
      }
      let fields: [String: Any] = [
        kSecValueData as String: Data(token.utf8),
        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      ]
      var status = SecItemUpdate(q as CFDictionary, fields as CFDictionary)
      if status == errSecItemNotFound {
        q.merge(fields) { _, new in new }
        status = SecItemAdd(q as CFDictionary, nil)
      }
      guard status == errSecSuccess else {
        throw Failure(String(localized: "Couldn’t save GitHub access to Keychain."))
      }
    }
    struct Backoff: LocalizedError {
      let until: Date
      var errorDescription: String? {
        String(localized: "GitHub rate limit reached. Retry after ")
          + until.formatted(date: .omitted, time: .shortened) + "."
      }
    }
    struct Failure: LocalizedError {
      var errorDescription: String?
      init(_ message: String) { errorDescription = message }
    }
    final class NoRedirect: NSObject, URLSessionTaskDelegate {
      func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
      ) {
        completionHandler(nil)
      }
    }
  }
#endif
