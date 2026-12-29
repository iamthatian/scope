#if HARU_ACCEPTANCE && targetEnvironment(simulator)
  import CryptoKit
  import EventKit
  import SwiftUI
  import UIKit

  #if TASKS
    // A local transport stub. No credentials or fixture contents go to GitHub.
    final class RepositoryFixture: URLProtocol, @unchecked Sendable {
      override class func canInit(with request: URLRequest) -> Bool { true }
      override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
      override func stopLoading() {}
      override func startLoading() {
        guard let url = request.url, url.host == "api.github.com",
          url.path.hasPrefix("/repos/fixture/sample/"), request.httpBody == nil,
          request.value(forHTTPHeaderField: "Cookie") == nil
        else {
          client?.urlProtocol(self, didFailWithError: URLError(.badURL))
          return
        }
        let auth = request.value(forHTTPHeaderField: "Authorization")
        let status = auth == "Bearer synthetic-only" ? 200 : (auth == nil ? 404 : 401)
        let file = url.path.contains("/pulls/") ? "pull" : "issue"
        let data = try? Data(contentsOf: URL.documentsDirectory.appending(path: file + ".json"))
        let response = HTTPURLResponse(
          url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data ?? Data())
        client?.urlProtocolDidFinishLoading(self)
      }
    }
  #endif

  @MainActor enum Acceptance {
    static func finish(_ message: String) {
      try? Data(message.utf8).write(
        to: URL.documentsDirectory.appending(path: "acceptance.txt"), options: .atomic)
    }
    struct Failure: LocalizedError {
      let message: String
      var errorDescription: String? { message }
    }
    static func require(_ condition: Bool, _ message: String) throws {
      if !condition { throw Failure(message: message) }
    }
    #if !TASKS
      static func checkMedia(_ w: AppModel) throws -> String {
        let root = URL.documentsDirectory.appending(path: "ImportFixtures")
        let manifest = root.appending(path: "expected.json")
        guard FileManager.default.fileExists(atPath: manifest.path) else { return "" }
        let cases = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: manifest))
        try require(cases.count == 3, "Incomplete media test manifest")
        for (name, expected) in cases {
          do {
            let before = Set(w.items.map(\.id))
            let batch = try TextCapture.migration(root.appending(path: name), kind: w.kind)
            _ = try w.captureText(batch)
            let reopened = AppModel()
            var hashes: [String] = []
            for row in reopened.items where !before.contains(row.id) {
              for key in Writing.spans(row.body).compactMap(\.fileKey) {
                let bytes = try reopened.file(key, for: row.id)
                hashes.append(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
              }
            }
            try require(!expected.isEmpty && hashes.sorted() == expected.sorted(), "Imported bytes: " + name)
          } catch {
            throw Failure(message: "Media fixture \(name): \(error)")
          }
        }
        return "PASS pinned media fixtures after reopen\n"
      }
    #endif
    static func check() async throws -> String {
      try require(
        Storage.benchmarkRoot != nil
          && ProcessInfo.processInfo.environment["HARU_DISPOSABLE"] == "1",
        "Missing isolated simulator")
      let html = Data("<h2>하루</h2><ol><li>🌱</li><li>שלום</li></ol>".utf8)
      try require(Formatting.markdown(html: html) == "## 하루\n1. 🌱\n2. שלום", "Rich clipboard")
      let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: folder) }
      let w = AppModel()
      // Two independent library keys on one disposable, signed-out simulator.
      let sender = try LibraryProtection.generate(w.kind)
      let recipient = try LibraryProtection.generate(w.kind)
      try require(sender.identifier != recipient.identifier, "Reused library key")
      let packet = try sender.sealCloud(html, name: "fixture")
      try require(
        try recipient.openCloud(packet, name: "fixture") == html, "Synchronizable key lookup")
      try require(
        (try? recipient.openCloud(packet, name: "other")) == nil, "Record identity ignored")
      var verified = "PASS local synchronizable Keychain lookup\n"
      #if TASKS
        var failures: [String] = []
        do { try await repository() } catch {
          failures.append("Repository " + error.localizedDescription)
        }
        do { try calendar(w) } catch { failures.append("Calendar " + error.localizedDescription) }
        if !failures.isEmpty { throw Failure(message: failures.joined(separator: " / ")) }
        return verified
          + "PASS native EventKit and Keychain, authenticated GitHub watch and rules (fixture), rich clipboard"
      #else
        verified += try checkMedia(w)
        let bytes = Data([1, 2, 255, 0, 10])
        try bytes.write(to: folder.appending(path: "Photo.jpg"))
        #if NOTES
          let enex = folder.appending(path: "Sample.enex")
          try
            "<en-export><note><title>Read</title><content><![CDATA[<en-note>하루</en-note>]]></content><tag>Book</tag></note></en-export>"
            .write(to: enex, atomically: true, encoding: .utf8)
          let note = try w.captureText(TextCapture.migration(enex, kind: .notes))
          try require(note.body.contains("하루") && note.tagIDs?.count == 1, "ENEX text and tag")
          let sub = folder.appending(path: "Folder")
          try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
          try "[[Source|Go]]\n![[Photo.jpg]]".write(
            to: sub.appending(path: "Linked.md"), atomically: true, encoding: .utf8)
          try "<p>Apple 🌱</p>".write(
            to: folder.appending(path: "Source.html"), atomically: true, encoding: .utf8)
          _ = try w.captureText(TextCapture.migration(folder, kind: .notes))
          let loaded = AppModel()
          guard let linked = loaded.items.first(where: { $0.title == "Linked" }),
            let source = loaded.items.first(where: { $0.title == "Source" }),
            let key = Writing.spans(linked.body).compactMap(\.fileKey).first
          else {
            throw Failure(message: "Notes folder or attachment")
          }
          try require(
            linked.collectionID != nil && linked.body.contains(source.id.uuidString)
              && source.body.contains("Apple 🌱"), "Nested note links")
          try require(try loaded.file(key, for: linked.id) == bytes, "Obsidian image bytes")
          return verified + "PASS local ENEX, Obsidian and Apple Notes fixtures and rich clipboard"
        #else
          let url = folder.appending(path: "Journal.json")
          let data =
            #"{"entries":[{"creationDate":"2001-01-02T00:00:00Z","text":"하루","starred":true},{"Date":"2001-01-04T01:00:00+01:00","Text":"Evening"}]}"#
          try data.write(to: url, atomically: true, encoding: .utf8)
          _ = try w.captureText(TextCapture.migration(url, kind: .journal))
          let entries = AppModel().items
          try require(
            entries.contains {
              $0.body == "하루" && $0.favorite == true
                && $0.date.timeIntervalSinceReferenceDate == 86400
            }, "Day One")
          try require(
            entries.contains {
              $0.body == "Evening" && $0.date.timeIntervalSinceReferenceDate == 259200
            }, "Diarium")
          try "<p>Apple day</p><img src='Photo.jpg'>".write(
            to: folder.appending(path: "2026-12-25 Friday.html"), atomically: true, encoding: .utf8)
          let imported = try w.captureText(TextCapture.migration(folder, kind: .journal))
          guard let key = Writing.spans(imported.body).compactMap(\.fileKey).first else {
            throw Failure(message: "Apple Journal media")
          }
          try require(try AppModel().file(key, for: imported.id) == bytes, "Journal media bytes")
          return verified
            + "PASS local Apple Journal, Day One and Diarium fixtures and rich clipboard"
        #endif
      #endif
    }
    #if TASKS
      static func repository() async throws {
        let issue = GitHubReference("https://github.com/fixture/sample/issues/1")!
        let pull = GitHubReference("https://github.com/fixture/sample/pull/2")!
        let key = issue.repository
        try require(try GitHubAccess.token(key) == nil, "Nonempty test Keychain")
        try GitHubAccess.set("synthetic-only", for: key)
        defer { try? GitHubAccess.set(nil, for: key) }
        let token = try GitHubAccess.token(key)
        try require(token == "synthetic-only", "Credential lookup")
        let result = try await issue.check(token: token)
        let pr = try await pull.check(token: token)
        try require(!result.title.isEmpty && pr.merged != nil, "Private response fields")
        let tasks = TaskList()
        var plan = ProjectPlan()
        plan.automations = [
          ProjectRule(trigger: "githubMerged", actions: [TaskRuleAction(kind: "complete")])
        ]
        let group = CollectionRecord(kind: .project, planning: plan, name: "Watch test")
        try require(tasks.saveGroup(group), "Save project rule")
        let item = Todo(
          title: "Watch", githubURL: pull.url.absoluteString, githubWatch: true, revision: 1,
          collectionID: group.id)
        _ = try TaskAccess.create([item])
        tasks.reload()
        let watcher = GitHubWatcher()
        await watcher.refresh(tasks)
        try require(tasks.item(item.id)?.githubState == pr.status, "Observed pull request")
        try require(
          (tasks.item(item.id)?.completed != nil) == (pr.merged == true), "Automatic completion")
        print("PASS authenticated GitHub watch and rules")
        try require((try? await issue.check(token: "expired")) == nil, "Revoked token")
        try GitHubAccess.set(nil, for: key)
        try require(try GitHubAccess.token(key) == nil, "Disconnect repository")
        try require((try? await issue.check()) == nil, "Private issue without credential")
      }
      static func calendar(_ w: TaskList) throws {
        let calendar = AppleCalendar()
        let store = EKEventStore()
        guard let source = store.sources.first(where: { $0.sourceType == .local }),
          var row = w.items.first
        else { throw Failure(message: "No local simulator calendar") }
        let test = EKCalendar(for: .event, eventStore: store)
        test.source = source
        test.title = "Haru fixture " + UUID().uuidString
        try store.saveCalendar(test, commit: true)
        defer { try? store.removeCalendar(test, commit: true) }
        try calendar.connectAuthorized()
        row.date = Date(timeIntervalSinceReferenceDate: 900_000_000)
        w.save(row)
        row = w.item(row.id)!
        let block = AppleCalendar.Draft(
          task: row, start: Date(timeIntervalSinceReferenceDate: 850_000_000), minutes: 45,
          destination: test.calendarIdentifier)
        calendar.save(block)
        try require(calendar.error == nil, calendar.error ?? "Calendar save")
        calendar.refresh()
        guard let initial = calendar.reviews.first(where: { $0.link.id == row.id }) else {
          throw Failure(message: "Missing block")
        }
        calendar.save(block)
        try require(calendar.error != nil, "Duplicate block accepted")
        row.title = "From Haru"
        w.save(row)
        row = w.item(row.id)!
        calendar.reviewLinks()
        guard let changed = calendar.reviews.first, changed.decision.status == "task" else {
          throw Failure(message: "Task change")
        }
        calendar.resolve(changed, task: row, useCalendar: false) { _ in nil }
        try require(calendar.error == nil, calendar.error ?? "Write to calendar")
        let editor = EKEventStore()
        guard let event = editor.event(withIdentifier: initial.id), event.title == row.title else {
          throw Failure(message: "Written event title")
        }
        event.title = "From Calendar"
        try editor.save(event, span: .thisEvent, commit: true)
        row.title = "Conflict"
        w.save(row)
        row = w.item(row.id)!
        calendar.disconnect()
        try calendar.connectAuthorized()
        guard let conflict = calendar.reviews.first, conflict.decision.status == "conflict" else {
          throw Failure(message: "Simultaneous edit")
        }
        calendar.resolve(conflict, task: row, useCalendar: true) { fields in
          guard w.change([row], "importBlock", .block(fields)) else { return nil }
          return w.item(row.id)
        }
        let restored = AppModel().item(row.id)
        try require(
          restored?.title == "From Calendar" && restored?.date == row.date
            && restored?.duration == 45, "Event import and deadline")
        w.reverseChange()
        try require(w.item(row.id)?.title == "Conflict", "Undo event change")
        calendar.unlink(conflict)
        try require(
          calendar.reviews.isEmpty && EKEventStore().event(withIdentifier: initial.id) != nil,
          "Unlink preserved event")
        calendar.disconnect()
      }
    #endif
  }
#endif

#if TASKS && HARU_ACCEPTANCE && targetEnvironment(simulator)
extension Acceptance {
  static func scheduleSnapshots() async throws {
    let w = TaskList()
    let day = Calendar.current.startOfDay(for: .now)
    let proof = Todo(title: "Review print proofs", planned: day, duration: 4320, revision: 1)
    let due = Todo(title: "Send to printer", date: Calendar.current.date(byAdding: .day, value: 2, to: day), revision: 1)
    let host = UIHostingController(rootView: AnyView(EmptyView()))
    guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.keyWindow
    else { throw Failure(message: "Missing test window") }
    window.addSubview(host.view)
    defer { host.view.removeFromSuperview() }
    func render<V: View>(_ content: V, _ name: String, _ width: CGFloat, _ dark: Bool) async throws {
      host.overrideUserInterfaceStyle = dark ? .dark : .light
      host.view.frame = CGRect(x: 0, y: 0, width: width, height: 480)
      host.rootView = AnyView(content.background(Color(uiColor: .systemBackground)).ignoresSafeArea())
      try await Task.sleep(for: .milliseconds(320))
      host.view.layoutIfNeeded()
      let png = UIGraphicsImageRenderer(bounds: host.view.bounds).pngData { _ in
        host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
      }
      try require(png.count > 3000, "Empty Timeline snapshot")
      try png.write(to: URL.documentsDirectory.appending(path: "timeline-\(name)-\(Int(width))-\(dark).png"))
    }
    w.browse(.all)
    w.layout = .timeline
    try await render(TaskSchedule(w: w, open: { _ in }), "empty", 360, false)
    _ = try TaskAccess.create([proof, due, Todo(title: "Choose paper", revision: 1)])
    w.reload()
    for dark in [false, true] {
      try await render(ScheduleArrangement(w: w), "arrangement", 360, dark)
      for zoom in ScheduleZoom.allCases {
        w.timelineScale = Double(zoom.rawValue)
        for width: CGFloat in [360, 960] {
          try await render(TaskSchedule(w: w, open: { _ in }), zoom.title, width, dark)
        }
      }
    }
  }
}
#endif
