import Combine
import Foundation

// Read a single committed generation on a worker thread. Only the standard
// portable archive is written, never a duplicate of a replica identity.
enum DailyBackup {
  static func folder(_ domain: Kind) throws -> URL {
    let fm = FileManager.default
    var path: URL
    if Kind.isTest || ProcessInfo.processInfo.environment["HARU_TEST_DIR"] != nil {
      path = try Storage.directory(domain.rawValue).appending(path: "Backups")
    } else {
      path = URL.applicationSupportDirectory.appending(path: "Haru/Backups/" + domain.rawValue)
    }
    try fm.createDirectory(
      at: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try path.setResourceValues(values)
    return path
  }
  static func list(_ folder: URL) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
    ).filter { url in
      guard url.pathExtension == "json", url.lastPathComponent.hasPrefix("daily-"),
        Int(url.deletingPathExtension().lastPathComponent.dropFirst(6)) != nil
      else { return false }
      let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      return info.isRegularFile == true && info.isSymbolicLink != true
    }.sorted { $0.lastPathComponent > $1.lastPathComponent }
  }
  static func protect(_ kind: Kind) throws {
    guard let key = try LibraryProtection.current(kind) else {
      throw CocoaError(.fileWriteNoPermission)
    }
    try protect(folder(kind), key: key)
  }
  static func protect(_ directory: URL, key: LibraryProtection) throws {
    for url in try list(directory) {
      let data = try Data(contentsOf: url)
      if data.starts(with: LibraryProtection.v3) {
        _ = try key.envelope(false, data, purpose: "snapshot", name: url.lastPathComponent)
        continue
      }
      if data.starts(with: LibraryProtection.magic) {
        _ = try key.open(data, purpose: "backup", name: url.lastPathComponent)
        continue
      }
      guard (try? JSONSerialization.jsonObject(with: data)) != nil else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let sealed = try key.envelope(true, data, purpose: "snapshot", name: url.lastPathComponent)
      guard try key.envelope(false, sealed, purpose: "snapshot", name: url.lastPathComponent) == data else {
        throw CocoaError(.fileWriteUnknown)
      }
      try sealed.write(to: url, options: .atomic)
    }
  }
  static func readable(_ url: URL, kind: Kind) throws -> Data {
    let data = try Data(contentsOf: url)
    guard data.starts(with: LibraryProtection.magic) || data.starts(with: LibraryProtection.v3)
      else { throw CocoaError(.fileReadCorruptFile) }
    guard let key = try LibraryProtection.current(kind) else {
      throw CocoaError(.fileReadNoPermission)
    }
    if data.starts(with: LibraryProtection.v3) {
      return try key.envelope(false, data, purpose: "snapshot", name: url.lastPathComponent)
    }
    return try key.open(data, purpose: "backup", name: url.lastPathComponent)
  }
  static func save<T: Entity>(_ type: T.Type, now: Date = Date()) throws -> [URL] {
    let folder = try folder(T.domain)
    let day = Int(Calendar.current.startOfDay(for: now).timeIntervalSince1970)
    let file = folder.appending(path: "daily-\(day).json")
    let prior = try list(folder)
    // contentsOfDirectory can resolve /tmp to /private/tmp or return relative URLs.
    // Compare filenames inside this one directory, never URL representation.
    if prior.contains(where: { $0.lastPathComponent == file.lastPathComponent }) { return prior }
    let request = try Storage.Request(T.domain, .backup)
    let snapshot = try Storage.perform(request, as: T.self)
    guard let items = snapshot.rows, let groups = snapshot.groups else {
      throw CocoaError(.fileReadCorruptFile)
    }
    if items.isEmpty && groups.isEmpty { return prior }
    let archive = LibraryArchive(
      domain: T.domain, format: 1, groups: groups, items: items, media: snapshot.media)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .secondsSince1970
    let bytes = try encoder.encode(archive)
    try Task.checkCancellation()
    let stored =
      try LibraryProtection.current(T.domain)?.envelope(
        true, bytes, purpose: "snapshot", name: file.lastPathComponent) ?? bytes
    try stored.write(to: file, options: .atomic)
    let committed = try list(folder)
    for old in committed.dropFirst(7) { try FileManager.default.removeItem(at: old) }
    return try list(folder)
  }
}

@MainActor final class BackupState<Record: Entity>: ObservableObject {
  @Published var files = [URL]()
  @Published var message: String?
  @Published var busy = false
  @Published var enabled: Bool
  private var lastDay: Date?
  private var checkedEncryption = false
  private static var key: String { "DailyBackup." + Record.domain.rawValue }
  init() { enabled = UserDefaults.standard.bool(forKey: Self.key) }
  func enable(_ on: Bool) {
    enabled = on
    UserDefaults.standard.set(on, forKey: Self.key)
    if on { refresh() }
  }
  func refresh() {
    guard !busy else { return }
    busy = true
    let save = enabled
    let migrate = !checkedEncryption
    Task {
      defer { busy = false }
      do {
        files = try await Task.detached(priority: .utility) {
          if migrate, let key = try LibraryProtection.current(Record.domain) {
            try DailyBackup.protect(DailyBackup.folder(Record.domain), key: key)
          }
          if save { return try DailyBackup.save(Record.self) }
          return try DailyBackup.list(DailyBackup.folder(Record.domain))
        }.value
        checkedEncryption = true
        if save && !files.isEmpty { lastDay = Date() }
        message = nil
      } catch { message = error.localizedDescription }
    }
  }
  func automatic() {
    if !checkedEncryption || (enabled && !Calendar.current.isDateInToday(lastDay ?? .distantPast)) { refresh() }
  }
}
