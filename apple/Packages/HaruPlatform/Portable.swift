import Foundation

struct TextCapture: Encodable {
  let richInput = true
  private static let limits = haruImportLimits()
  static let fileLimit = Int(limits.fileBytes)

  var id = UUID()
  var title = ""
  var body = ""
  var html = false
  var source = ""
  var date: Date?
  var format: String?
  var relative: String?
  var assets: [String: Data]?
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
      info.st_size <= min(remaining, Self.fileLimit)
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
    let zipped = !isFolder && url.pathExtension.lowercased() == "zip"
    let archive = zipped ? try ImportArchive.open(path: url.path) : nil
    if !isFolder && !zipped {
      var file = try read([url])[0]
      let suffix = url.pathExtension.lowercased()
      guard kind == .journal && suffix == "json" || kind == .notes && suffix == "enex" else {
        throw CocoaError(.fileReadUnsupportedScheme)
      }
      file.format = kind == .journal ? "journalJSON" : "enex"
      return [file]
    }
    // Archive entries are virtual URLs used only for classification and sorting.
    let root: URL
    if zipped {
      root = URL(fileURLWithPath: "/", isDirectory: true)
    } else {
      // The enumerator can return /private/tmp even when Foundation preserves /tmp.
      guard let canonical = realpath(url.path, nil) else { throw CocoaError(.fileReadNoPermission) }
      defer { free(canonical) }
      root = URL(fileURLWithFileSystemRepresentation: canonical, isDirectory: true, relativeTo: nil)
    }
    var candidates = [URL]()
    if let archive {
      candidates = archive.names().map { root.appendingPathComponent($0, isDirectory: false) }
    } else {
      var failure: Error?
      guard let walker = FileManager.default.enumerator(
        at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants],
        errorHandler: { _, error in failure = error; return false })
      else { throw CocoaError(.fileReadNoPermission) }
      for case let file as URL in walker {
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        if info.isSymbolicLink == true { walker.skipDescendants(); continue }
        if info.isRegularFile == true { candidates.append(file) }
        guard candidates.count <= Int(limits.files + limits.items) else { throw CocoaError(.fileReadTooLarge) }
      }
      if let failure { throw failure }
    }
    var files = [URL]()
    var jsonFiles = [URL]()
    var names = [String]()
    func relativeName(_ file: URL) throws -> String {
      let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
      guard file.path.hasPrefix(prefix) else { throw CocoaError(.fileReadNoPermission) }
      // Foundation decomposes names when converting a file URL back to a path.
      // Preserve the exact spelling for openat. Virtual ZIP paths use NFC.
      let name = String(file.path.dropFirst(prefix.count))
      return zipped ? name.precomposedStringWithCanonicalMapping : name
    }
    for file in candidates {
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
      guard names.count <= Int(limits.files), files.count + jsonFiles.count <= Int(limits.items) else {
        throw CocoaError(.fileReadTooLarge)
      }
    }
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
    let directory: Int32 = zipped ? -1 : open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
    guard zipped || directory >= 0 else { throw CocoaError(.fileReadNoPermission) }
    defer { if directory >= 0 { close(directory) } }
    func load(_ path: String, _ remaining: inout Int) throws -> Data {
      guard let archive else { return try readAsset(path, directory: directory, remaining: &remaining) }
      let bytes = try archive.read(name: path, budget: UInt64(remaining))
      remaining -= bytes.count
      return bytes
    }
    var textBudget = Self.fileLimit
    var batch = try ordered.map { file in
      let bytes = try load(try relativeName(file), &textBudget)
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
    let context = HaruContext(domain: kind.rawValue, path: "", index: nil, now: nil)
    let data = try haruExecute(operation: .migrationPlan(data: payload, names: names), context: context, key: nil)
    let reply = try JSONDecoder().decode(Storage.Reply<String>.self, from: data)
    var remaining = Int(limits.mediaBytes)
    var assets = [String: Data]()
    let available = Set(names)
    for path in reply.names ?? [] {
      guard available.contains(path) else { throw CocoaError(.fileReadNoPermission) }
      assets[path] = try load(path, &remaining)
    }
    batch[0].assets = assets
    return batch
  }
  static func read(_ urls: [URL]) throws -> [Self] {
    var remaining = Self.fileLimit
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
struct MarkdownBundle {
  struct Page: Decodable {
    let name, text: String
    let date: Date?
  }
  let pages: [Page]
  let media: [String: Data]
  let journal: Bool

  static func validComponent(_ name: String) -> Bool {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return !trimmed.isEmpty && !trimmed.hasPrefix(".") && !trimmed.hasPrefix("~")
      && name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil
  }

  func writeNewFolder(named name: String, in parent: URL) throws -> URL {
    let names = pages.map(\.name)
    guard parent.isFileURL, Self.validComponent(name), !pages.isEmpty,
          names.allSatisfy(Self.validComponent), media.keys.allSatisfy(Self.validComponent),
          Set(names).count == names.count, media.isEmpty || !names.contains("media")
    else { throw CocoaError(.fileWriteInvalidFileName) }
    let destination = parent.appending(component: name, directoryHint: .isDirectory)
    let wrapper = folder()
    var coordinationError: NSError?
    var result: Result<URL, Error>?
    NSFileCoordinator().coordinate(writingItemAt: destination, options: [], error: &coordinationError) { url in
      result = Result {
        var created = [CreatedEntry]()
        do {
          try Self.write(wrapper, at: url, created: &created)
          return url
        } catch {
          for entry in created.reversed() { entry.rollback() }
          throw error
        }
      }
    }
    if let coordinationError { throw coordinationError }
    guard let result else { throw CocoaError(.fileWriteUnknown) }
    return try result.get()
  }

  private struct CreatedEntry {
    let path: String
    let identity: stat

    // Never recursively delete a destination. Another process may have
    // replaced a file or added unrelated files during a failed export.
    func rollback() {
      var current = stat()
      guard lstat(path, &current) == 0, current.st_dev == identity.st_dev,
            current.st_ino == identity.st_ino else { return }
      if current.st_mode & S_IFMT == S_IFDIR { rmdir(path) }
      else { unlink(path) }
    }
  }

  // FileWrapper.write may remove an existing directory on failure. Create
  // every entry exclusively instead, including the top-level directory.
  private static func write(_ wrapper: FileWrapper, at url: URL, created: inout [CreatedEntry]) throws {
    var identity = stat()
    if wrapper.isDirectory, let children = wrapper.fileWrappers {
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
      guard lstat(url.path, &identity) == 0, identity.st_mode & S_IFMT == S_IFDIR else {
        throw CocoaError(.fileWriteUnknown)
      }
      created.append(CreatedEntry(path: url.path, identity: identity))
      for (name, child) in children {
        try write(child, at: url.appending(component: name), created: &created)
      }
    } else if wrapper.isRegularFile, let bytes = wrapper.regularFileContents {
      let fd = open(url.path, O_CREAT | O_WRONLY | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
      guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      guard fstat(fd, &identity) == 0 else { throw CocoaError(.fileWriteUnknown) }
      created.append(CreatedEntry(path: url.path, identity: identity))
      try file.write(contentsOf: bytes)
      try file.close()
    } else {
      throw CocoaError(.fileWriteUnknown)
    }
  }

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
}
extension Library {
  func captureText(_ sources: [TextCapture], append: Record? = nil) throws -> Record {
    guard !hasDrafts else { throw CocoaError(.fileWriteUnknown) }
    var documents = sources
    let assets = documents.first?.assets
    if assets != nil { documents[0].assets = nil }
    let request = try Storage.Request(kind, .capture(
      data: String(decoding: JSONEncoder().encode(documents), as: UTF8.self), names: assets?.keys.sorted(),
      media: assets?.mapValues { $0.base64EncodedString() }, id: append?.id.uuidString,
      revision: append.map { Int64($0.revision) }), now: Date())
    guard let row = try Storage.perform(request, as: Record.self).rows?.first else {
      throw CocoaError(.fileWriteUnknown)
    }
    notify_post(kind.scheme + ".changed")
    reload()
    return row
  }
  func markdown(_ rows: [Record]) throws -> MarkdownBundle {
    guard !hasDrafts else { throw CocoaError(.fileWriteUnknown) }
    let request = try Storage.Request(kind, .markdown(targets: JSONEncoder().encode(rows.map { ItemTarget(id: $0.id, revision: $0.revision) })))
    let result = try Storage.perform(request, as: MarkdownBundle.Page.self)
    return MarkdownBundle(
      pages: result.rows ?? [], media: result.media ?? [:], journal: kind == .journal)
  }
}
