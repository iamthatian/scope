import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct TextCapture: Encodable {
  var id = UUID()
  var title = ""
  var body = ""
  var html = false
  var source = ""
  var date: Date?
  var format: String?
  var relative: String?
  var assets: [String: Data]?
  private struct Plan: Encodable {
    let action = "migrationPlan"
    let domain: String
    let names: [String]
    let data: String
  }
  private static func readAsset(_ path: String, directory: Int32, remaining: inout Int) throws
    -> Data
  {
    guard !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else {
      throw CocoaError(.fileReadNoPermission)
    }
    let fd = openat(directory, path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
    guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0,
      info.st_size <= min(remaining, 32 * 1024 * 1024)
    else { throw CocoaError(.fileReadTooLarge) }
    guard let bytes = try handle.read(upToCount: Int(info.st_size) + 1), bytes.count == info.st_size
    else { throw CocoaError(.fileReadCorruptFile) }
    remaining -= bytes.count
    return bytes
  }
  static func migration(_ url: URL, kind: Kind) throws -> [Self] {
    let granted = url.startAccessingSecurityScopedResource()
    defer { if granted { url.stopAccessingSecurityScopedResource() } }
    let isFolder = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
    if !isFolder {
      var file = try read([url])[0]
      let suffix = url.pathExtension.lowercased()
      guard kind == .journal && suffix == "json" || kind == .notes && suffix == "enex" else {
        throw CocoaError(.fileReadUnsupportedScheme)
      }
      file.format = kind == .journal ? "journalJSON" : "enex"
      return [file]
    }
    // Foundation may enumerate /tmp using its canonical /private/tmp path.
    guard let canonical = realpath(url.path, nil) else { throw CocoaError(.fileReadNoPermission) }
    defer { free(canonical) }
    let root = URL(fileURLWithFileSystemRepresentation: canonical, isDirectory: true, relativeTo: nil)
    var failure: Error?
    guard
      let walker = FileManager.default.enumerator(
        at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants],
        errorHandler: { _, error in
          failure = error
          return false
        })
    else { throw CocoaError(.fileReadNoPermission) }
    var files = [URL]()
    var jsonFiles = [URL]()
    var names = [String]()
    func relativeName(_ file: URL) throws -> String {
      let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
      guard file.path.hasPrefix(prefix) else { throw CocoaError(.fileReadNoPermission) }
      return String(file.path.dropFirst(prefix.count))
    }
    for case let file as URL in walker {
      let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      if info.isSymbolicLink == true {
        walker.skipDescendants()
        continue
      }
      guard info.isRegularFile == true else { continue }
      let suffix = file.pathExtension.lowercased()
      let relative = try relativeName(file)
      let parent = relative.split(separator: "/").dropLast().map { $0.lowercased() }
      let journalMedia = kind == .journal && parent.contains {
        ["media", "resources", "photos", "videos", "audios", "attachments"].contains($0)
      }
      // Apple Notes can export text and HTML files as attachments, too.
      if journalMedia || (kind == .notes && parent.contains("attachments") &&
        !["md", "markdown"].contains(suffix)) {
        names.append(relative)
      } else if suffix == "json" && kind == .journal {
        jsonFiles.append(file)
      } else if ["md", "markdown", "html", "htm", "txt"].contains(suffix)
        || (kind == .notes && suffix == "enex") {
        files.append(file)
      } else {
        names.append(relative)
      }
      guard names.count <= 100000, files.count + jsonFiles.count <= 5000 else {
        throw CocoaError(.fileReadTooLarge)
      }
    }
    if let failure { throw failure }
    if kind == .journal {
      // A JSON archive may include instructions or text attachments. A dated
      // Apple export can also have an undated HTML index and metadata JSON.
      let dated = files.filter { file in
        let name = file.deletingPathExtension().lastPathComponent
        return name.range(of: #"^[0-9]{4}[-.][0-9]{2}[-.][0-9]{2}"#, options: .regularExpression) != nil
      }
      if !dated.isEmpty || !jsonFiles.isEmpty {
        let selected = Set(dated)
        for file in files where !selected.contains(file) { names.append(try relativeName(file)) }
        files = dated.isEmpty ? jsonFiles : dated
      }
    }
    guard !files.isEmpty else { throw CocoaError(.fileReadUnsupportedScheme) }
    let ordered = files.sorted { $0.path < $1.path }
    let directory = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
    guard directory >= 0 else { throw CocoaError(.fileReadNoPermission) }
    defer { close(directory) }
    // Open documents through the same pinned directory as their attachments.
    var textBudget = 32 * 1024 * 1024
    var batch = try ordered.map { file in
      let bytes = try readAsset(try relativeName(file), directory: directory, remaining: &textBudget)
      guard let body = String(data: bytes, encoding: .utf8) else {
        throw CocoaError(.fileReadInapplicableStringEncoding)
      }
      return Self(title: file.deletingPathExtension().lastPathComponent, body: body,
                  html: ["htm", "html"].contains(file.pathExtension.lowercased()))
    }
    let parser = DateFormatter()
    parser.locale = Locale(identifier: "en_US_POSIX")
    parser.dateFormat = "yyyy-MM-dd"
    for index in batch.indices {
      batch[index].relative = try relativeName(ordered[index])
      if kind == .notes && ordered[index].pathExtension.lowercased() == "enex" {
        batch[index].format = "enex"
      } else if kind == .journal && ordered[index].pathExtension.lowercased() == "json" {
        batch[index].format = "journalJSON"
      } else if kind == .journal {
        let key = String(batch[index].title.prefix(10)).replacingOccurrences(of: ".", with: "-")
        guard let day = parser.date(from: key), parser.string(from: day) == key else {
          throw NSError(
            domain: "Haru", code: 1,
            userInfo: [
              NSLocalizedDescriptionKey: "Journal filenames must begin with YYYY-MM-DD. Check "
                + batch[index].title
            ])
        }
        batch[index].date = day
      } else {
        batch[index].title = String(
          ordered[index].deletingPathExtension().path.dropFirst(root.path.count)
        ).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      }
    }
    let payload = String(decoding: try JSONEncoder().encode(batch), as: UTF8.self)
    let plan = Plan(domain: kind.rawValue, names: names, data: payload)
    let input = String(decoding: try JSONEncoder().encode(plan), as: UTF8.self)
    let reply = try JSONDecoder().decode(
      Storage.Reply<String>.self, from: Data(haruCommand(input: input).utf8))
    if let message = reply.error {
      throw NSError(domain: "Haru", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    var remaining = 64 * 1024 * 1024
    var assets = [String: Data]()
    let available = Set(names)
    for path in reply.names ?? [] {
      guard available.contains(path) else { throw CocoaError(.fileReadNoPermission) }
      assets[path] = try readAsset(path, directory: directory, remaining: &remaining)
    }
    batch[0].assets = assets
    return batch
  }
  static func read(_ urls: [URL]) throws -> [Self] {
    var remaining = 32 * 1024 * 1024
    return try urls.map { url in
      let granted = url.startAccessingSecurityScopedResource()
      defer { if granted { url.stopAccessingSecurityScopedResource() } }
      let info = try url.resourceValues(forKeys: [
        .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
      ])
      guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
        size <= remaining
      else { throw CocoaError(.fileReadTooLarge) }
      let data = try Data(contentsOf: url)
      remaining -= data.count
      guard remaining >= 0, let text = String(data: data, encoding: .utf8) else {
        throw CocoaError(.fileReadInapplicableStringEncoding)
      }
      return Self(
        title: url.deletingPathExtension().lastPathComponent, body: text,
        html: ["htm", "html"].contains(url.pathExtension.lowercased()))
    }
  }
}
struct MarkdownBundle: FileDocument {
  struct Page: Decodable {
    let name, text: String
    let date: Date?
  }
  static var readableContentTypes: [UTType] { [.folder] }
  let pages: [Page]
  let media: [String: Data]
  let journal: Bool
  init(pages: [Page], media: [String: Data], journal: Bool) {
    self.pages = pages
    self.media = media
    self.journal = journal
  }
  init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
  func folder() -> FileWrapper {
    var files = [String: FileWrapper]()
    for page in pages {
      var text = page.text
      if journal, let date = page.date { text = "# " + date.ISO8601Format() + "\n\n" + text }
      files[page.name] = FileWrapper(regularFileWithContents: Data(text.utf8))
    }
    if !media.isEmpty {
      files["media"] = FileWrapper(
        directoryWithFileWrappers: media.mapValues { FileWrapper(regularFileWithContents: $0) })
    }
    return FileWrapper(directoryWithFileWrappers: files)
  }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { folder() }
}
extension Library {
  func captureText(_ sources: [TextCapture], append: Record? = nil) throws -> Record {
    guard !hasDrafts else { throw CocoaError(.fileWriteUnknown) }
    var request = try Storage.Request(kind, "capture")
    request.now = Date()
    request.id = append?.id
    request.revision = append?.revision
    var documents = sources
    if let assets = documents.first?.assets {
      request.names = assets.keys.sorted()
      request.media = assets
      documents[0].assets = nil
    }
    request.data = String(decoding: try JSONEncoder().encode(documents), as: UTF8.self)
    guard let row = try Storage.perform(request, as: Record.self).rows?.first else {
      throw CocoaError(.fileWriteUnknown)
    }
    notify_post(kind.scheme + ".changed")
    reload()
    return row
  }
  func markdown(_ rows: [Record]) throws -> MarkdownBundle {
    guard !hasDrafts else { throw CocoaError(.fileWriteUnknown) }
    var request = try Storage.Request(kind, "markdown")
    request.targets = rows.map { ItemTarget(id: $0.id, revision: $0.revision) }
    let result = try Storage.perform(request, as: MarkdownBundle.Page.self)
    return MarkdownBundle(
      pages: result.rows ?? [], media: result.media ?? [:], journal: kind == .journal)
  }
}
