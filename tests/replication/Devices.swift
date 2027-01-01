import CloudKit
import Foundation

/// Separate process per phase. Only immutable CloudKit record payloads cross roots.
@main struct Devices {
  @MainActor static func main() throws {
    guard let root = ProcessInfo.processInfo.environment["HARU_TEST_DIR"],
      root.contains("/haru-devices.")
    else { fatalError("Use scripts/replicas.sh") }
    let dir = URL(fileURLWithPath: root)
    let side = dir.lastPathComponent
    let exchange = dir.deletingLastPathComponent()
    let phase = CommandLine.arguments[1]
    let notes = Library<Note>()
    let journal = Library<Entry>()
    let tasks = Library<Todo>()
    precondition(notes.ready && tasks.ready && journal.ready)
    let base = "한글\n🍀\n1. first\n  • nested\n2. last\n- [ ] test\n## End"
    let asset = Data(repeating: 37, count: DomainTransport.inlineLimit + 113)
    func attach<T: Entity>(_ library: Library<T>) throws {
      let row = library.items[0]
      let target = try library.stageFile(asset, for: row.id)
      library.binding(row, \.body).wrappedValue += "\n[사진.jpg](" + target + ")"
    }
    func checkAsset<T: Entity>(_ library: Library<T>) throws {
      let row = library.items[0]
      guard let target = Writing.spans(row.body).compactMap(\.target).first else {
        fatalError("Missing file reference")
      }
      let data = try library.file(String(target.dropFirst("haru-file:".count)), for: row.id)
      precondition(data == asset)
    }
    func splitAttachment(_ body: String) -> (String, String) {
      guard let range = body.range(of: "\n[사진.jpg](") else {
        fatalError("Missing attachment reference in \(body.debugDescription)")
      }
      return (String(body[..<range.lowerBound]), String(body[range.lowerBound...]))
    }
    func bodyWithoutAttachment(_ body: String) -> String {
      guard let range = body.range(of: #"\[사진.jpg\]\(haru-file:[^)]+\)"#, options: .regularExpression) else {
        fatalError("Missing attachment reference in \(body.debugDescription)")
      }
      return body.replacingCharacters(in: range, with: "")
    }
    switch phase {
    case "seed":
      let note = Note(title: "Launch", body: base)
      notes.save(note)
      try TaskAccess.derive("Ship", from: note.ref)
      tasks.reload()
      var task = tasks.items[0]
      task.body = notes.items[0].body
      try task.setSemanticRuns(notes.items[0].richRuns ?? [])
      tasks.save(task)
      precondition(tasks.error == nil)
      tasks.reload()
      journal.save(Entry(date: Date(), body: base))
      try attach(notes)
      try attach(tasks)
      try attach(journal)
    case "offline":
      try checkAsset(notes)
      try checkAsset(tasks)
      try checkAsset(journal)
      func edit<T: Entity>(_ library: Library<T>) {
        let row = library.items[0]
        let (content, fileLine) = splitAttachment(row.body)
        let text =
          side == "A"
          ? "Start\n" + content.replacingOccurrences(of: "2. last", with: "2. inserted\n3. last")
          : content.replacingOccurrences(of: "☐ test", with: "☑ test") + "\n끝"
        library.binding(row, \.body).wrappedValue = text + fileLine
      }
      edit(notes)
      edit(tasks)
      edit(journal)
      for body in [notes.items[0].body, tasks.items[0].body, journal.items[0].body] {
        let content = bodyWithoutAttachment(body)
        if side == "A" {
          precondition(content.hasPrefix("Start\n") && content.contains("2. inserted\n3. last"))
        } else {
          precondition(content.contains("☑ test") && content.contains("\n끝"))
        }
      }
      try checkAsset(notes)
      try checkAsset(tasks)
      try checkAsset(journal)
      if side == "A" {
        notes.binding(notes.items[0], \.folder).wrappedValue = "Design"
        tasks.binding(tasks.items[0], \.project).wrappedValue = "Haru"
        journal.binding(journal.items[0], \.trashed).wrappedValue = true
      } else {
        notes.binding(notes.items[0], \.pinned).wrappedValue = true
        tasks.flushDocumentWrites()
        let preview = try TaskAccess.previews(for: notes.items[0].ref).rows![0]
        try TaskAccess.toggle(preview, from: notes.items[0].ref, day: nil)
      }
    case "verify":
      precondition(notes.items.count == 1 && journal.items.count == 1 && tasks.items.count == 1)
      let note = notes.items[0]
      let task = tasks.items[0]
      let entry = journal.items[0]
      try checkAsset(notes)
      try checkAsset(tasks)
      try checkAsset(journal)
      let mergedContent = bodyWithoutAttachment(note.body)
      precondition(mergedContent.hasPrefix("Start\n"))
      precondition(mergedContent.contains("2. inserted\n3. last"))
      precondition(mergedContent.contains("☑ test"))
      precondition(mergedContent.hasSuffix("End\n\n끝"))
      precondition(bodyWithoutAttachment(task.body) == mergedContent)
      precondition(bodyWithoutAttachment(entry.body) == mergedContent)
      precondition(note.pinned && note.folder == "Design")
      precondition(
        task.completed != nil && task.project == "Haru")
      precondition(entry.trashed)
      precondition(task.links[0].target == note.ref)
      let day = try TaskAccess.previews(for: entry.ref, day: entry.date)
      precondition(day.rows?.first?.id == task.id)
    default: break
    }
    precondition(notes.error == nil && tasks.error == nil && journal.error == nil)
    for domain in Kind.allCases {
      let transport = DomainTransport(domain: domain, account: "fixture")
      let state = try transport.bind().state
      let cursor = Data(("cursor-" + domain.rawValue).utf8)
      let out = exchange.appending(path: side + domain.rawValue + ".json")
      let incoming = exchange.appending(path: (side == "A" ? "B" : "A") + domain.rawValue + ".json")
      switch phase {
      case "send", "retry":
        let batch = try transport.pending()
        precondition(!batch.isEmpty)
        let wire = try batch.map { packet in
          let ck = try transport.record(packet)
          let wirePacket = try DomainTransport.packet(ck)
          #if HARU_CIPHER_TEST
            precondition(
              wirePacket.payload != packet.payload
                && wirePacket.payload.starts(with: LibraryProtection.cloudMagic))
          #else
            precondition(wirePacket == packet)
          #endif
          let decoded = try transport.decode(ck)
          precondition(decoded == packet)
          return wirePacket
        }
        if phase == "retry" {
          let previous = try JSONDecoder().decode(
            [Storage.Packet].self, from: Data(contentsOf: out))
          precondition(previous.map(\.name) == wire.map(\.name))
          #if !HARU_CIPHER_TEST
            precondition(previous == wire)
          #endif
          try transport.acknowledge(wire.map(\.name))
        } else {
          try JSONEncoder().encode(wire).write(to: out, options: .atomic)
        }
      case "receive":
        let batch = try JSONDecoder().decode(
          [Storage.Packet].self, from: Data(contentsOf: incoming))
        for raw in batch.reversed() {
          let record = CKRecord(
            recordType: DomainTransport.recordType, recordID: DomainTransport.id(raw.name))
          record["payload"] = raw.payload as NSData
          let packet = try transport.decode(record)
          _ = try transport.receive(packet)
          let duplicate = try transport.receive(packet)
          precondition(!duplicate.changed && duplicate.quarantineReason == nil)
        }
        try transport.persist(cursor)
      case "verify":
        #if HARU_CIPHER_TEST
          let marker = dir.appending(path: "fail-closed-" + domain.rawValue)
          var vault = [Data: Data]()
          func unlock() throws -> LibraryProtection {
            try LibraryProtection.resolve(domain, at: marker, load: { vault[$0] },
              store: { vault[$0] = $1 })
          }
          let refused = try? LibraryProtection.resolve(domain, at: marker, load: { _ in nil },
            store: { _, _ in throw CocoaError(.fileWriteNoPermission) })
          precondition(refused == nil && !FileManager.default.fileExists(atPath: marker.path))
          let key = try unlock()
          let reopened = try unlock()
          precondition(vault.count == 1 && reopened.identifier == key.identifier)
          vault.removeAll()
          precondition((try? unlock()) == nil && vault.isEmpty)
          try Data([1]).write(to: marker)
          precondition((try? unlock()) == nil && vault.isEmpty)
          let local = try LibraryProtection.current(domain)!
          let other = exchange.appending(path: side == "A" ? "B" : "A")
            .appending(path: domain.rawValue).appending(path: "protection-v1")
          let otherID = try Data(contentsOf: other)
          precondition(otherID != local.identifier)
          let database = try Storage.Request(domain, .load(version: nil)).path
          let header = try Data(contentsOf: URL(fileURLWithPath: database)).prefix(16)
          precondition(header.count == 16 && !header.starts(with: Data("SQLite format 3".utf8)))
          let original = Data("cipher test".utf8)
          let legacy = try local.seal(original, purpose: "cloud", name: "prior")
          let legacyClear = try local.openCloud(legacy, name: "prior")
          precondition(legacyClear == original)
          // Simulate CloudKit winning the race with the sender's Keychain item.
          let sender = try LibraryProtection.generate(domain)
          let delayed = try sender.sealCloud(original, name: "delayed")
          let token = delayed.dropFirst(LibraryProtection.cloudMagic.count).prefix(32)
            .map { String(format: "%02x", $0) }.joined()
          let syncFile = exchange.appending(path: token)
          let published = try Data(contentsOf: syncFile)
          try FileManager.default.removeItem(at: syncFile)
          do {
            _ = try local.openCloud(delayed, name: "delayed")
            preconditionFailure("Missing sync key must block the packet")
          } catch is LibraryProtection.PendingSyncKey {}
          try published.write(to: syncFile, options: .withoutOverwriting)
          let replayed = try local.openCloud(delayed, name: "delayed")
          precondition(replayed == original)
          do {
            _ = try local.openCloud(delayed, name: "wrong")
            preconditionFailure("Wrong record name must fail authentication")
          } catch {
            precondition(!(error is LibraryProtection.PendingSyncKey))
          }
          var packet = try local.sealCloud(original, name: "new")
          precondition((try? local.openCloud(packet, name: "other")) == nil)
          packet[packet.count - 1] ^= 1
          precondition((try? local.openCloud(packet, name: "new")) == nil)
          let recovered = try LibraryProtection(domain, recovery: key.recovery)
          precondition(recovered.databaseKey == key.databaseKey)
          precondition((try? LibraryProtection(domain == .notes ? .journal : .notes, recovery: key.recovery)) == nil)
          let folder = try DailyBackup.folder(domain)
          let backup = folder.appending(path: "daily-1.json")
          let clear = Data(#"{"text":"private backup"}"#.utf8)
          try clear.write(to: backup)
          try DailyBackup.protect(folder, key: key)
          try DailyBackup.protect(folder, key: recovered)
          var sealed = try Data(contentsOf: backup)
          precondition(sealed.range(of: clear) == nil)
          let restored = try recovered.envelope(false, sealed, purpose: "snapshot", name: backup.lastPathComponent)
          precondition(restored == clear)
          sealed[sealed.count - 1] ^= 1
          precondition((try? key.envelope(false, sealed, purpose: "snapshot", name: backup.lastPathComponent)) == nil)
        #endif
        let pending = try transport.pending()
        precondition(pending.isEmpty && state == cursor)
        let large = Storage.Packet(
          name: "u1-" + String(repeating: "a", count: 64),
          payload: Data(repeating: 42, count: DomainTransport.inlineLimit + 1))
        let record = try transport.record(large)
        precondition(record["asset"] is CKAsset && record["payload"] == nil)
        let decoded = try transport.decode(record)
        precondition(decoded == large)
        try FileManager.default.removeItem(at: transport.assetURL(large.name))
        let wrong = DomainTransport(domain: domain, account: "wrong")
        do {
          _ = try wrong.bind()
          fatalError("Account fence failed")
        } catch {}
      default: break
      }
    }
    print("PASS", side, phase)
  }
}
