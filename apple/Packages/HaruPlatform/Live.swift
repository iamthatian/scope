#if HARU_LIVE_TEST
  import CloudKit
  import Foundation
  import Security

  // Only the dedicated Xcode LiveTest configuration compiles this entry point.
  // Each phase is a new process. A missing fixture directory must never fall back
  // to an existing library, even when provisioning fails.
  @main enum Live {
    static let run = UUID(uuidString: ProcessInfo.processInfo.environment["HARU_LIVE_ID"] ?? "")!
      .uuidString
    static let domain = Product.kind
    static let phase = CommandLine.arguments[1]
    static let local = URL.applicationSupportDirectory.appending(path: "HaruLiveTests/" + run)
    static let bytes = Data(repeating: 51, count: DomainTransport.inlineLimit + 113)
    static let body = "Synthetic 한글 " + run
    static var legacy = false

    static func directory(_ name: String) throws -> URL {
      if legacy { return local.appending(path: "Legacy/" + name) }
      let side = phase == "receive" ? "B" : "A"
      if name == "Journal" {
        guard domain == .journal else { throw CocoaError(.fileReadNoPermission) }
        return local.appending(path: "Private/" + side)
      }
      let id = "group.haru." + name.lowercased()
      guard let task = SecTaskCreateFromSelf(nil),
        let groups = SecTaskCopyValueForEntitlement(
          task, "com.apple.security.application-groups" as CFString, nil) as? [String],
        groups.contains(id)
      else { throw CocoaError(.fileReadNoPermission) }
      return try Storage.groupDirectory(name).appending(path: "HaruLiveTests/" + run + "/" + side)
    }

    static func check(_ condition: Bool, _ reason: String) throws {
      if !condition {
        throw NSError(domain: "HaruLive", code: 1, userInfo: [NSLocalizedDescriptionKey: reason])
      }
    }
    @MainActor static func execute<T: Entity>(_ seed: T) async throws {
      if phase == "migrate" {
        legacy = true
        let old = Library<T>()
        try check(old.ready && old.items.isEmpty, "Fixture was not empty")
        var row = seed
        let url = try old.stageFile(bytes, for: row.id)
        row.body = body + "\n[file.bin](" + url + ")"
        old.save(row)
        try check(old.items.count == 1 && old.error == nil, "Seed write failed")
        let source = try Storage.Request(domain, "load").path
        legacy = false
        try Storage.importSnapshot(domain, from: source)
        let copy = Library<T>()
        try check(copy.items == old.items, "Projection changed after migration")
        var refused = false
        do { try Storage.importSnapshot(domain, from: source) } catch { refused = true }
        try check(refused, "Overwrote migrated library")
        legacy = true
        try check(Library<T>().items == old.items, "Rollback failed")
        legacy = false
        if domain == .tasks {
          try Data(run.utf8).write(to: Storage.directory("Integration").appending(path: "probe"))
        }
        print("PASS migrated library, original preserved, repeat refused")
        return
      }
      if phase == "cross" {
        let task = Library<Todo>()
        try check(
          task.items.count == 1 && task.items[0].body.hasPrefix(body), "Missing shared task")
        try check(
          try Data(contentsOf: Storage.directory("Integration").appending(path: "probe"))
            == Data(run.utf8), "Wrong integration group")
        do {
          _ = try Storage.groupDirectory("Journal")
          throw NSError(domain: "Unexpected shared Journal", code: 1)
        } catch CocoaError.fileReadNoPermission {}
        print("PASS cross-process Tasks and Integration groups, Journal excluded")
        return
      }
      if phase == "purgeFixtures" {
        let manager = FileManager.default
        // All test processes have exited. Remove only this run's isolated roots.
        for name in domain == .tasks ? ["Tasks", "Integration"] : domain == .notes ? ["Notes"] : [] {
          let root = try Storage.groupDirectory(name).appending(path: "HaruLiveTests/" + run)
          if manager.fileExists(atPath: root.path) { try manager.removeItem(at: root) }
        }
        if domain == .journal && manager.fileExists(atPath: local.path) {
          try manager.removeItem(at: local)
        }
        return
      }
      let cloud = CKContainer(identifier: "iCloud.dev.ianpark.haru-" + domain.rawValue.lowercased())
      let status = try await cloud.accountStatus()
      try check(status == .available, "iCloud unavailable (status \(status.rawValue))")
      let owner = try await cloud.userRecordID().recordName
      let db = cloud.privateCloudDatabase
      let zone = DomainTransport.zone
      if phase == "cleanup" {
        do { _ = try await db.deleteRecordZone(withID: zone) } catch let e as CKError
          where e.code == .zoneNotFound || e.code == .unknownItem
        {}
        print("PASS disposable zone removed")
        return
      }
      let bridge = DomainTransport(domain: domain, account: owner)
      let cursor = try bridge.bind()
      let before = try bridge.pending()
      if phase == "upload" {
        try check(before.count >= 2 && cursor == nil, "Migration lost outbox")
        // CKSyncEngine must bootstrap the empty zone on its own.
      } else if phase == "receive" {
        try check(
          before.isEmpty && cursor == nil && Library<T>().items.isEmpty, "Replica B not empty")
      } else {
        try check(cursor != nil && before.isEmpty, "Missing durable cursor or acknowledgement")
      }
      let engine = CloudSync(domain: domain) { if let error = $0 { print("Engine:", error) } }
      await engine.syncNow()
      try check(await engine.isBound, "Sync engine stopped")
      let library = Library<T>()
      try check(library.items.count == 1, "Expected one replicated item")
      var row = library.items[0]
      try check(row.body.hasPrefix(body), "Unexpected content")
      guard let target = Writing.spans(row.body).compactMap(\.target).first else {
        throw CocoaError(.fileReadCorruptFile)
      }
      try check(
        try library.file(String(target.dropFirst("haru-file:".count)), for: row.id) == bytes,
        "Asset mismatch")
      if phase == "upload" {
        for packet in before {
          let record = try await db.record(for: DomainTransport.id(packet.name))
          try check(try DomainTransport.packet(record).payload.starts(with: LibraryProtection.cloudMagic),
            "Server payload was not encrypted")
          try check(try bridge.decode(record) == packet, "Server payload mismatch")
        }
      } else if phase == "receive" {
        row.body += "\nFrom B"
        library.save(row)
        try check(try library.error == nil && !bridge.pending().isEmpty, "B write failed")
        await engine.syncNow()
      } else {
        try check(row.body.hasSuffix("\nFrom B"), "Return edit missing")
      }
      try check(try bridge.pending().isEmpty, "Outbox did not drain")
      print("PASS", phase, "text, attachment and acknowledgements")
    }

    @MainActor static func main() async {
      guard CommandLine.arguments.count == 2,
        ["migrate", "cross", "upload", "receive", "verify", "cleanup", "purgeFixtures"].contains(phase),
        ProcessInfo.processInfo.environment["HARU_LIVE_ID"].flatMap(UUID.init(uuidString:)) != nil
      else { exit(2) }
      // Do not leave a test process hanging on an offline device.
      alarm(180)
      do {
        switch domain {
        case .tasks: try await execute(Todo(title: "Fixture"))
        case .notes: try await execute(Note(title: "Fixture"))
        case .journal: try await execute(Entry(date: Date()))
        }
      } catch {
        print("FAIL", domain.rawValue, phase, error)
        exit(1)
      }
    }
  }
#endif
