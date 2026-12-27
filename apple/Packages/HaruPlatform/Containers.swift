import Foundation

extension Storage {
  // Dedicated test builds and Debug benchmark schemes use disposable libraries.
  static let benchmarkRoot: URL? = {
    #if HARU_SEARCH_E2E && HARU_CIPHER_TEST
    return URL.temporaryDirectory.appending(path: "haru-devices." + UUID().uuidString)
    #else
    #if os(iOS) && DEBUG
    if ProcessInfo.processInfo.environment["HARU_UX_BENCH"] == "1" {
      // Rust caches SQLite connections on worker threads until process exit.
      // Reclaim only the previous benchmark process's disposable files.
      let root = URL.temporaryDirectory.appending(path: "haru-device-benchmark")
      try? FileManager.default.removeItem(at: root)
      return root.appending(path: UUID().uuidString)
    }
    #endif
    return nil
    #endif
  }()
  // Journal stays private. Only the two opt-in domain stores and the derived
  // integration index may use App Group containers.
  static func groupDirectory(_ name: String) throws -> URL {
    guard ["Notes", "Tasks", "Integration"].contains(name),
      let container = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: "group.haru." + name.lowercased())
    else { throw CocoaError(.fileReadNoPermission) }
    return container
  }

  static func importSnapshot(_ kind: Kind, from old: String) throws {
    var request = try Request(kind, "migrationSnapshot")
    request.data = old
    _ = try perform(request, as: String.self)
  }

  #if os(macOS) && HARU_APP_GROUPS && !HARU_LIVE_TEST
    // Called before opening a store, so a failed migration never creates a
    // blank database that masks the existing library on the next launch.
    static func prepareLibrary(_ kind: Kind, destination: String) throws {
      if FileManager.default.fileExists(atPath: destination) { return }
      guard kind == Product.kind else {
        throw NSError(
          domain: "Haru", code: 1,
          userInfo: [
            NSLocalizedDescriptionKey: "Open Haru " + kind.rawValue
              + " once to prepare its library."
          ])
      }
      guard let home = getpwuid(getuid())?.pointee.pw_dir else {
        throw CocoaError(.fileReadUnknown)
      }
      let source = URL(fileURLWithPath: String(cString: home))
        .appending(path: "Library/Application Support/Haru/Local")
        .appending(path: kind.rawValue).appending(path: kind.rawValue.lowercased() + ".sqlite")
      var info = stat()
      if lstat(source.path, &info) != 0 {
        if errno == ENOENT { return }
        throw CocoaError(.fileReadNoPermission)
      }
      guard (info.st_mode & S_IFMT) == S_IFREG else { throw CocoaError(.fileReadInvalidFileName) }
      try importSnapshot(kind, from: source.path)
    }
  #endif

  static func directory(_ domain: String) throws -> URL {
    let manager = FileManager.default
    #if HARU_LIVE_TEST
      let folder = try Live.directory(domain)
    #else
      let test = benchmarkRoot?.path ??
        (Bundle.main.object(forInfoDictionaryKey: "HaruTestDirectory") as? String)
        ?? ProcessInfo.processInfo.environment["HARU_TEST_DIR"]
      let folder: URL
      #if os(iOS) && DEBUG && HARU_APP_GROUPS
      if Live.active {
        let isolated = Live.local.appending(path: domain)
        try manager.createDirectory(at: isolated, withIntermediateDirectories: true)
        return isolated
      }
      #endif
      if let test {
        folder = URL(fileURLWithPath: test).appending(path: domain)
      } else {
        #if HARU_APP_GROUPS
          if domain == "Journal" {
            folder = URL.applicationSupportDirectory.appending(path: "Journal")
          } else {
            folder = try groupDirectory(domain)
          }
        #else
          folder = URL.applicationSupportDirectory.appending(path: "Haru/Local/" + domain)
        #endif
      }
    #endif
    try manager.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return folder
  }
}

// Quick Look and AVAudioRecorder require filesystem URLs. Keep clear files
// private and remove only our own abandoned sessions on the next launch.
enum MediaStaging {
  static let root = FileManager.default.temporaryDirectory.appending(path: "HaruMedia-v1")
  static let session = UUID().uuidString
  static let sweep: Void = {
    let fm = FileManager.default
    guard let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
    for folder in folders where UUID(uuidString: folder.lastPathComponent) != nil && folder.lastPathComponent != session {
      let lock = open(folder.appending(path: "lease").path, O_RDWR | O_NOFOLLOW)
      guard lock >= 0 else { continue }
      defer { close(lock) }
      if flock(lock, LOCK_EX | LOCK_NB) == 0 { try? fm.removeItem(at: folder) }
    }
  }()
  private static let base: Result<URL, Error> = Result {
    _ = sweep
    let url = root.appending(path: session)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // Keep the lock descriptor for the lifetime of this process.
    let fd = open(url.appending(path: "lease").path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_EXLOCK, 0o600)
    guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
    return url
  }
  static func make() throws -> URL {
    let url = try base.get().appending(path: UUID().uuidString)
    var attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
    #if os(iOS)
    attrs[.protectionKey] = FileProtectionType.complete
    #endif
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: attrs)
    return url
  }
}
