#if HARU_LIVE_TEST || (os(iOS) && DEBUG && HARU_APP_GROUPS)
  import CloudKit
  import Foundation
  import Security

  #if os(macOS)
    @main
  #endif
  enum Live {
    #if os(iOS)
      static let active = ProcessInfo.processInfo.environment["HARU_LIVE_ID"] != nil
      #if TASKS
        static let domain = Kind.tasks
      #elseif JOURNAL
        static let domain = Kind.journal
      #else
        static let domain = Kind.notes
      #endif
      static let phase = ProcessInfo.processInfo.environment["HARU_LIVE_PHASE"] ?? ""
    #else
      static let domain = Product.kind
      static let phase = CommandLine.arguments[1]
    #endif
    static let run = UUID(uuidString: ProcessInfo.processInfo.environment["HARU_LIVE_ID"] ?? "")!
      .uuidString
    static let local = URL.applicationSupportDirectory.appending(path: "HaruLiveTests/" + run)
    static let bytes = Data(repeating: 51, count: DomainTransport.inlineLimit + 113)
    static let block = run.replacingOccurrences(of: "-", with: "").lowercased()
    static let body = "Synthetic 한글 " + run
    // A board-only attachment must survive independently of body-file references.
    static let boardImage = Data(base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
    static func board(_ image: String, returned: Bool) -> [String: BoardCard] {
      [
        "card": BoardCard(text: "한글 " + run, x: returned ? 212 : 12, y: 45, target: "picture"),
        "picture": BoardCard(text: "Pixel", x: returned ? 660 : 460, y: 45, image: image),
        "stroke": BoardCard(text: "", x: 110, y: 285,
          ink: returned ? [[0,0],[11,18],[20,1],[32,10]] : [[0,0],[11,18],[20,1]],
          weight: 4, pigment: "blue", pressure: returned ? [0,0.25,1,0.5] : [0,0.25,1])
      ]
    }
    #if os(macOS)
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

    #endif
    static func check(_ condition: Bool, _ reason: String) throws {
      if !condition {
        throw NSError(domain: "HaruLive", code: 1, userInfo: [NSLocalizedDescriptionKey: reason])
      }
    }
    @MainActor static var boardMetrics = ""
    @MainActor static func exerciseBoard<T: Entity>(_ library: Library<T>) throws {
      guard let first = library.items.first as? Note, let original = first.board else { return }
      var times = [Double]()
      for i in 0..<26 {
        guard var note = library.items.first as? Note else { throw CocoaError(.fileReadCorruptFile) }
        let start = ProcessInfo.processInfo.systemUptime
        var cards = original
        if i != 25 {
          for key in ["card","picture"] { cards[key]?.x += CGFloat(i + 1) }
          cards["stroke"]?.ink?.append([CGFloat(i+1),12])
          cards["stroke"]?.pressure?.append(CGFloat(i)/24)
          cards["card"]?.text += " #"+String(i)
        }
        note.board = cards
        guard let row = note as? T else { throw CocoaError(.fileReadCorruptFile) }
        library.save(row)
        let elapsed = (ProcessInfo.processInfo.systemUptime - start)*1000
        try check(library.error == nil && (library.items.first as? Note)?.board == cards,
                  library.error ?? "Incorrect edit")
        if i > 0 && i < 25 { times.append(elapsed) }
      }
      times.sort()
      boardMetrics = String(format: "Board save 24 edits p50 %.3f p95 %.3f ms", times[11], times[22])
      print(boardMetrics)
    }
    @MainActor static func execute<T: Entity>(_ seed: T) async throws {
      #if os(macOS)
        if phase == "migrate" {
          legacy = true
          let old = Library<T>()
          try check(old.ready && old.items.isEmpty, "Fixture was not empty")
          var row = seed
          let url = try old.stageFile(bytes, for: row.id)
          guard let linked = Writing.edit("linkBlock", text: body, selection: NSRange(location: 0, length: 0),
                                          label: block), linked.anchor == block
          else { throw CocoaError(.fileWriteUnknown) }
          row.body = linked.body + "\n[file.bin](" + url + ")"
          if var note = row as? Note {
            let file = try old.stageFile(boardImage, for: row.id)
            note.board = board(String(file.dropFirst("haru-file:".count)), returned: false)
            guard let updated = note as? T else { throw CocoaError(.fileReadCorruptFile) }
            row = updated
          }
          old.save(row)
          try check(old.items.count == 1 && old.error == nil, "Seed write failed")
          try exerciseBoard(old)
          let source = try Storage.Request(domain, .load(version: nil)).path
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
          #if TASKS
            if ProcessInfo.processInfo.environment["HARU_VERIFY_WATCHES"] == "1" {
              let fixture = Library<Todo>()
              var plan = ProjectPlan()
              plan.automations = [
                ProjectRule(trigger: "githubMerged", actions: [TaskRuleAction(kind: "complete")])
              ]
              let group = CollectionRecord(kind: .project, planning: plan, name: "Disposable watch")
              try check(fixture.saveGroup(group), "Could not store the project rule")
              var task = fixture.items[0]
              task.collectionID = group.id
              task.githubURL = "https://github.com/apple/swift-collections/pull/923"
              fixture.save(task)
              task = fixture.items[0]
              task.githubWatch = true
              fixture.save(task)
              try check(
                fixture.error == nil && fixture.items[0].githubWatch == true,
                "Cannot enable fixture watch")
            }
          #endif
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
          if let key = try LibraryProtection.fixtureKey(domain) { try key.removeFixtureKeys() }
          let manager = FileManager.default
          // All test processes have exited. Remove only this run's isolated roots.
          for name in domain == .tasks
            ? ["Tasks", "Integration"] : domain == .notes ? ["Notes"] : []
          {
            let root = try Storage.groupDirectory(name).appending(path: "HaruLiveTests/" + run)
            if manager.fileExists(atPath: root.path) { try manager.removeItem(at: root) }
          }
          // Journal runs last and needs its key marker in the shared test root.
          if domain == .journal && manager.fileExists(atPath: local.path) {
            try manager.removeItem(at: local)
          }
          return
        }
      #endif
      try check(DomainTransport.zone.zoneName == "HaruTest-" + run, "Refusing non-fixture zone")
      try check(try LibraryProtection.current(domain) != nil, "Encryption required")
      let cloud = CKContainer(identifier: "iCloud.dev.ianpark.haru-" + domain.rawValue.lowercased())
      let status = try await cloud.accountStatus()
      try check(status == .available, "iCloud unavailable (status \(status.rawValue))")
      let owner = try await cloud.userRecordID().recordName
      let db = cloud.privateCloudDatabase
      let zone = DomainTransport.zone
      #if os(macOS)
        if phase == "cleanup" {
          do { _ = try await db.deleteRecordZone(withID: zone) } catch let e as CKError
            where e.code == .zoneNotFound || e.code == .unknownItem
          {}
          print("PASS disposable zone removed")
          return
        }
      #endif
      let bridge = DomainTransport(domain: domain, account: owner)
      let cursor = try bridge.bind().state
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
      // CloudKit can deliver a record before Keychain delivers its sync key.
      // Reuse the app's recovery path, including the last durable cursor.
      let engine = CloudSync(domain: domain) { if let error = $0 { print("Engine:", error) } }
      for attempt in 0..<20 {
        await engine.syncNow()
        if await engine.isBound {
          if phase == "upload" { break }
          if let current = Library<T>().items.first {
            if phase == "receive"
              || (phase == "confirm" ? current.trashed : current.body.hasSuffix("\nFrom B"))
            {
              break
            }
          }
        } else {
          let waiting = await engine.waitingForKey
          try check(waiting && attempt < 19, "Sync engine stopped while importing")
        }
        try await Task.sleep(for: .seconds(3))
      }
      try check(await engine.isBound, "Sync engine stopped")
      let library = Library<T>()
      try check(library.items.count == 1, "Expected one replicated item")
      var row = library.items[0]
      try check(row.body.hasPrefix(body), "Unexpected content")
      let resolved = Writing.edit("findBlock", text: row.body,
                                  selection: NSRange(location: 0, length: 0), label: block)
      try check(resolved?.location == 0 && resolved?.length == body.utf16.count,
                "Paragraph link lost after replication")
      #if TASKS && os(macOS)
        if ProcessInfo.processInfo.environment["HARU_VERIFY_WATCHES"] == "1" {
          let tasks = TaskList()
          guard let task = tasks.items.first, task.githubWatch == true,
            let address = task.githubURL,
            address == "https://github.com/apple/swift-collections/pull/923",
            let ref = GitHubReference(address)
          else { throw NSError(domain: "Missing watch", code: 1) }
          try check(
            tasks.catalog.groups(.project).first(where: { $0.id == task.collectionID })?.planning?
              .automations?.first?.trigger == "githubMerged", "Missing synced automation")
          if phase == "receive" {
            await tasks.githubWatcher.refresh(tasks) { reference, tag in
              guard reference == ref else { throw URLError(.badURL) }
              return try await reference.fetch(token: nil, etag: tag)
            }
            try check(
              tasks.githubWatcher.errors[task.id] == nil,
              tasks.githubWatcher.errors[task.id] ?? "Public GitHub check failed")
            library.reload()
            row = library.items[0]
            print("PASS live GitHub read and rule on replica B")
          }
          if phase == "verify" || phase == "receive" {
            try check(
              (row as? Todo)?.githubState == "merged" && (row as? Todo)?.completed != nil,
              "Missing automatic completion")
            print("PASS GitHub status, rule and completion", phase)
          }
        }
      #endif
      if let note = row as? Note {
        guard let image = note.board?["picture"]?.image else { throw CocoaError(.fileReadCorruptFile) }
        try check(note.board == board(image, returned: phase == "verify" || phase == "confirm"),
          "Whiteboard geometry, text, connection or stroke mismatch")
        try check(try library.file(image, for: note.id) == boardImage, "Board-only image mismatch")
        print("PASS whiteboard", phase, "cards, connection, stroke and image bytes")
      }
      // The Markdown importer stores the destination in a semantic run.
      guard let link = row.richRuns?.first(where: {
        $0.kind == "url" && $0.value.hasPrefix("haru-file:")
      }), NSMaxRange(link.range) <= row.body.utf16.count,
        (row.body as NSString).substring(with: link.range) == "file.bin"
      else {
        throw NSError(domain: "HaruLive.MissingAttachmentLink", code: 1)
      }
      try check(
        try library.file(String(link.value.dropFirst("haru-file:".count)), for: row.id) == bytes,
        "Asset mismatch")
      print("PASS paragraph link and attachment bytes", phase)
      if phase == "upload" {
        guard let key = try LibraryProtection.current(domain) else { throw CocoaError(.fileReadNoPermission) }
        let security = SecureZone(cloud: cloud, transport: bridge, local: key)
        let current = try await security.load()
        print("PASS server manifest")
        for packet in before {
          let record = try await db.record(for: DomainTransport.id(packet.name))
          try check(
            try DomainTransport.packet(record).payload.starts(with: LibraryProtection.v3),
            "Server payload was not encrypted")
          try check(try security.packet(record, session: current.session) == packet, "Server payload mismatch")
          print("PASS encrypted server packet", packet.payload.count)
        }
      } else if phase == "receive" {
        try check(row.body.hasSuffix("\nfile.bin") && !row.trashed, "Unexpected starting state")
        if var note = row as? Note, let image = note.board?["picture"]?.image {
          try exerciseBoard(library)
          guard let latest = library.items.first as? Note else { throw CocoaError(.fileReadCorruptFile) }
          note = latest
          note.board = board(image, returned: true)
          guard let updated = note as? T else { throw CocoaError(.fileReadCorruptFile) }
          row = updated
        }
        row.body += "\nFrom B"
        if let runs = row.richRuns { try row.setSemanticRuns(runs) }
        library.save(row)
        try check(try library.error == nil && !bridge.pending().isEmpty, "B write failed")
        await engine.syncNow()
      } else {
        try check(row.body.hasSuffix("\nFrom B"), "Return edit missing")
        if phase == "confirm" {
          try check(row.trashed, "Mac trash did not propagate after relaunch")
        } else if ProcessInfo.processInfo.environment["HARU_PAIRED"] == "1" {
          #if TASKS
            guard let task = row as? Todo else { throw CocoaError(.fileReadCorruptFile) }
            TaskList().trash(task)
          #else
            try check(library.organize([row], "trash"), "Trash failed")
          #endif
          try check(try !bridge.pending().isEmpty, "Missing trash update")
          await engine.syncNow()
        }
      }
      try check(try bridge.pending().isEmpty, "Outbox did not drain")
      try check(try bridge.bind().state != nil, "Cursor missing")
      if phase == "receive" {
        try check(Library<T>().items.first?.body.hasSuffix("\nFrom B") == true, "Edit not durable")
      }
      print("PASS", phase, "text, attachment and acknowledgements")
    }

    #if os(iOS)
      @MainActor static func phone() async -> String {
        let result = URL.cachesDirectory.appending(path: "haru-" + run + "-" + phase + ".txt")
        let status: String
        do {
          try check(active && ["receive", "confirm", "purge"].contains(phase), "Invalid phase")
          if phase == "purge" {
            if let key = try LibraryProtection.fixtureKey(domain) { try key.removeFixtureKeys() }
            if FileManager.default.fileExists(atPath: local.path) {
              try FileManager.default.removeItem(at: local)
            }
          } else {
            switch domain {
            case .tasks: try await execute(Todo(title: "Fixture"))
            case .notes: try await execute(Note(title: "Fixture"))
            case .journal: try await execute(Entry(date: Date()))
            }
          }
          status = "PASS " + domain.rawValue + " " + phase + " " + run
        } catch {
          status = "FAIL " + domain.rawValue + " " + phase + " " + error.localizedDescription
        }
        let report = boardMetrics.isEmpty ? status : status + "\n" + boardMetrics
        try? Data(report.utf8).write(to: result, options: .atomic)
        return status
      }
    #else
      @MainActor static func main() async {
        guard CommandLine.arguments.count == 2,
          ["migrate", "cross", "upload", "receive", "verify", "cleanup", "purgeFixtures"].contains(
            phase),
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
    #endif
  }
#endif
