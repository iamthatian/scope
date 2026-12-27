import Foundation

// Each extension only receives access to its own staging directory. The host
// commits a reviewed draft through normal Rust capture before removing the file.
struct ShareInbox {
  let directory: URL
  init(root: URL) { directory = root.appendingPathComponent("Inbox", isDirectory: true) }
  init?(app: String) {
    guard ["Journal", "Notes", "Tasks"].contains(app),
      let root = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: "group.haru.capture." + app.lowercased())
    else { return nil }
    self.init(root: root)
  }
  func enqueue(_ text: String) throws {
    let bytes = Data(text.utf8)
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, bytes.count <= 1024 * 1024
    else { throw CocoaError(.fileWriteInvalidFileName) }
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let url = directory.appendingPathComponent(UUID().uuidString + ".txt")
    #if os(iOS)
      try bytes.write(to: url, options: [.atomic, .completeFileProtection])
    #else
      try bytes.write(to: url, options: .atomic)
    #endif
  }
  func pending() throws -> [URL] {
    guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
    ).filter {
      $0.pathExtension == "txt"
        && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil
    }.sorted { $0.path < $1.path }
  }
}
