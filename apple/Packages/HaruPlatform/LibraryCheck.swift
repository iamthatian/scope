#if os(macOS) && HARU_APP_GROUPS && !HARU_LIVE_TEST
  import AppKit
  import LocalAuthentication
  import os
  import Darwin

  // Xcode's dogfood scheme runs the signed app in its own sandbox to prepare
  // the library before the GUI opens. No content or account identifiers in logs.
  enum LibraryCheck {
    @MainActor static func handleCommand() -> Bool {
      if CommandLine.arguments.dropFirst().first == "--dry-run-v3" {
        do {
          let dryRun = try dryRunCurrentLibrary()
          print("PASS V3 copy dry-run", Product.kind.rawValue, dryRun.summary)
        } catch {
          fputs("V3 migration failed: \(error.localizedDescription)\n", stderr)
          exit(1)
        }
        return true
      }
      if CommandLine.arguments.dropFirst().first == "--inspect-v3" {
        do {
          let protection = try requiredProtection()
          let source = try liveDatabaseURL()
          let reply = haruV3Inspect(
            domain: Product.kind.rawValue, path: source.path, key: protection.databaseKey)
          print("V3 source inspection", Product.kind.rawValue, try aggregateLine(reply))
        } catch {
          fputs("V3 inspection failed: \(error.localizedDescription)\n", stderr)
          exit(1)
        }
        return true
      }
      if CommandLine.arguments.dropFirst().first == "--verify-keychain" {
        do {
          try LibraryProtection.verifyKeychain(Product.kind)
          print("PASS signed Keychain round trip", Product.kind.rawValue)
        } catch {
          print("Keychain check failed", error.localizedDescription)
          exit(1)
        }
        return true
      }
      if CommandLine.arguments.dropFirst().first == "--haru-automation-v1" {
        AutomationHost.run()
        return true
      }
      guard CommandLine.arguments.dropFirst().first == "--check-library" else {
        return false
      }
      do {
        let kind = Product.kind
        guard CloudSync.provisioned(kind) else { throw CocoaError(.fileReadNoPermission) }
        let request = try Storage.Request(kind, .libraryStatus)
        let result = try Storage.perform(request, as: String.self)
        guard let stats = result.dataStatus else { throw CocoaError(.fileReadCorruptFile) }
        #if TASKS
          // Verify the launch decoder without rebuilding the shared link index.
          var load = try Storage.Request(kind, .load(version: nil))
          load.index = nil
          do {
            let library = try Storage.perform(load, as: Todo.self)
            guard let rows = library.rows else { throw CocoaError(.fileReadCorruptFile) }
            print("Decoded tasks", rows.count)
          } catch DecodingError.dataCorrupted(let context) {
            print("Invalid format at", context.codingPath.map(\.stringValue))
            throw CocoaError(.fileReadCorruptFile)
          }
        #endif
        print(
          kind.rawValue, stats, "syncEnabled", UserDefaults.standard.bool(forKey: "HaruCloudSync"))
      } catch {
        print("Library check failed:", error.localizedDescription)
        exit(1)
      }
      return true
    }

    private struct DryRunResult {
      let summary: String
    }

    private static func liveDatabaseURL() throws -> URL {
      let directory = try Storage.directory(Product.kind.rawValue)
      return directory.appending(path: Product.kind.rawValue.lowercased() + ".sqlite")
    }

    private static func requiredProtection() throws -> LibraryProtection {
      guard let protection = try LibraryProtection.current(Product.kind) else {
        throw CocoaError(.fileReadNoPermission)
      }
      return protection
    }

    private static func validatedSummary(_ reply: String) throws -> String {
      guard let data = reply.data(using: .utf8),
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { throw CocoaError(.fileReadCorruptFile) }
      if let error = object["error"] as? String {
        throw NSError(domain: "HaruV3", code: 1, userInfo: [NSLocalizedDescriptionKey: error])
      }
      guard let summary = object["summary"] as? [String: Any],
        let schema = summary["schema"] as? Int,
        let rows = summary["rows"] as? Int,
        let documents = summary["documents"] as? Int,
        let typedRows = summary["typed_rows"] as? Int,
        let v3 = summary["v3"] as? Int,
        let legacy = summary["legacy"] as? Int,
        let mediaRows = summary["media_rows"] as? Int,
        let mediaBytes = summary["media_bytes"] as? Int,
        let references = summary["attachment_references"] as? Int,
        let revisions = summary["revision_sum"] as? Int
      else { throw CocoaError(.fileReadCorruptFile) }
      guard schema == 16, documents == v3, legacy == 0 else {
        throw CocoaError(.fileReadCorruptFile)
      }
      return
        "schema=\(schema) rows=\(rows) documents=\(documents) typed_rows=\(typedRows) v3=\(v3) legacy=\(legacy) revision_sum=\(revisions) attachment_refs=\(references) media_rows=\(mediaRows) media_bytes=\(mediaBytes) conservation=passed"
    }

    private static func aggregateLine(_ reply: String) throws -> String {
      guard let data = reply.data(using: .utf8),
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { throw CocoaError(.fileReadCorruptFile) }
      if let error = object["error"] as? String {
        throw NSError(domain: "HaruV3", code: 1, userInfo: [NSLocalizedDescriptionKey: error])
      }
      guard let summary = object["summary"] as? [String: Any] else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let keys = [
        "schema", "rows", "documents", "typed_rows", "v3", "legacy", "invalid",
        "recovery_tickets", "recovery_reasons", "promotion_diagnostics", "recovery_only", "revision_sum",
        "attachment_references", "media_rows", "media_bytes",
      ]
      return keys.compactMap { key in
        summary[key].map { "\(key)=\($0)" }
      }.joined(separator: " ")
    }

    private static func dryRunCurrentLibrary() throws -> DryRunResult {
      let source = try liveDatabaseURL()
      let protection = try requiredProtection()
      let root = FileManager.default.temporaryDirectory
        .appending(path: "HaruV3DryRun-" + UUID().uuidString)
      try FileManager.default.createDirectory(
        at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { try? FileManager.default.removeItem(at: root) }
      let work = root.appending(path: source.lastPathComponent)
      let reply = haruV3DryRun(
        domain: Product.kind.rawValue, sourcePath: source.path, workPath: work.path,
        key: protection.databaseKey)
      return DryRunResult(summary: try validatedSummary(reply))
    }
  }

  // A separate invocation of the owning executable holds an immutable grant.
  // Nothing listens on a socket, and neither paths nor keys cross the pipes.
  @MainActor private enum AutomationHost {
    struct Grant: Decodable {
      let domain, access, actor: String
      let collection: String?
    }
    static func confirm(_ title: String, detail: String) throws {
      NSApplication.shared.setActivationPolicy(.accessory)
      NSApp.activate(ignoringOtherApps: true)
      let alert = NSAlert()
      alert.messageText = title
      alert.informativeText = detail
      alert.addButton(withTitle: "Deny")
      alert.addButton(withTitle: "Allow")
      guard alert.runModal() == .alertSecondButtonReturn else { throw CocoaError(.userCancelled) }
    }
    static func authorize(_ grant: Grant) throws {
      let kind = Product.kind
      guard grant.domain == kind.rawValue, ["read", "write", "destructive"].contains(grant.access),
        grant.actor.utf8.count <= 96,
        !grant.actor.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }
        ),
        grant.collection.map({
          $0.hasPrefix("group:") && UUID(uuidString: String($0.dropFirst(6))) != nil
        }) ?? true
      else { throw CocoaError(.fileReadNoPermission) }
      let scope = grant.collection ?? "all collections, including history and attachments"
      let access =
        grant.access == "destructive"
        ? "read, write, trash and restore" : grant.access == "write" ? "read and write" : "read"
      try confirm(
        "Allow automation in Haru " + kind.rawValue + "?",
        detail:
          "This process can \(access) \(scope) for up to five minutes. It can send results to other services. Only allow a session you just started.\n\nUnverified label  \(grant.actor)"
      )
      #if JOURNAL
        let context = LAContext()
        let finished = DispatchSemaphore(value: 0)
        let allowed = OSAllocatedUnfairLock(initialState: false)
        context.evaluatePolicy(
          .deviceOwnerAuthentication, localizedReason: "Allow Haru Journal automation"
        ) { ok, _ in
          allowed.withLock { $0 = ok }
          finished.signal()
        }
        guard finished.wait(timeout: .now() + 60) == .success, allowed.withLock({ $0 }) else {
          context.invalidate()
          throw CocoaError(.fileReadNoPermission)
        }
      #endif
    }
    static func encoded(_ value: Any) throws -> String {
      String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
    }
    static func send(_ reply: String) {
      FileHandle.standardOutput.write(Data((reply + "\n").utf8))
    }
    static func run() {
      do {
        guard let line = readLine() else { return }
        let grant = try JSONDecoder().decode(Grant.self, from: Data(line.utf8))
        var until = Date.distantPast
        while let command = readLine() {
          if Date() >= until {
            try authorize(grant)
            until = Date().addingTimeInterval(300)
          }
          do {
            let reply = try autoreleasepool { try perform(line, command) }
            send(reply)
          } catch { send(try encoded(["error": error.localizedDescription])) }
        }
      } catch {
        send(#"{"error":"Automation was denied or the request was invalid","closed":true}"#)
      }
    }
    static func perform(_ grant: String, _ command: String) throws -> String {
      let kind = Product.kind
      let request = try Storage.Request(kind, .libraryStatus)
      let protection = try LibraryProtection.current(kind)
      func invoke(_ input: String) -> String {
        haruAutomation(
          domain: kind.rawValue, path: request.path, index: request.index,
          key: protection?.databaseKey, grant: grant, command: input)
      }
      let reply = invoke(command)
      guard let object = try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any]
      else {
        throw CocoaError(.fileReadCorruptFile)
      }
      if object["changed"] as? Bool == true { notify_post(kind.scheme + ".changed") }
      guard let platform = object["platform"] as? String else { return reply }
      let args = object["args"] as? [String: Any]
      let data = object["data"] as? [String: Any]
      if platform == "ocr", let payload = data?["payload"] as? String,
        let bytes = Data(base64Encoded: payload), let name = args?["name"] as? String
      {
        let text = try TextRecognition.extract(bytes)
        return invoke(try encoded(["action": "recognize", "name": name, "data": text]))
      }
      #if TASKS || JOURNAL
        let calendar = AppleCalendar()
        if platform == "calendarEvents", let at = object["date"] as? Double {
          calendar.date = Date(timeIntervalSinceReferenceDate: at)
          try confirm(
            "Share Apple Calendar events?",
            detail: "Return all event titles and times on "
              + calendar.date.formatted(date: .long, time: .omitted) + " to this process.")
          try calendar.connectAuthorized()
          let events: [[String: Any]] = calendar.events.map { event in
            [
              "title": event.title, "calendar": event.calendar, "allDay": event.allDay,
              "start": event.start.timeIntervalSinceReferenceDate,
              "end": event.end.timeIntervalSinceReferenceDate,
            ]
          }
          return try encoded(["result": ["rows": events]])
        }
        #if TASKS
          if platform == "publishBlock", let row = (data?["rows"] as? [[String: Any]])?.first,
            let title = row["title"] as? String, let start = row["start"] as? Double,
            let end = row["end"] as? Double,
            let key = args?["id"] as? String, let id = UUID(uuidString: key),
            let revision = args?["revision"] as? Int
          {
            try calendar.connectAuthorized()
            guard let destination = args?["destination"] as? String ?? calendar.defaultDestination,
              let name = calendar.calendars.first(where: { $0.calendarIdentifier == destination })?
                .title
            else { throw CocoaError(.fileWriteNoPermission) }
            let date = Date(timeIntervalSinceReferenceDate: start)
            let minutes = Int(((end - start) / 60).rounded())
            try confirm(
              "Add a block to " + name + "?",
              detail: "\(date.formatted()) · \(minutes) min\n\(title)")
            calendar.save(
              .init(
                task: Todo(id: id, title: title, revision: revision), start: date,
                minutes: minutes, destination: destination))
            if let error = calendar.error { return try encoded(["error": error]) }
            return try encoded(["result": row])
          }
        #endif
      #endif
      throw CocoaError(.featureUnsupported)
    }
  }
#endif
