import Foundation

// Exercise the exact Swift encoders, UniFFI and SQLite in a disposable root.
@main enum CaptureBridge {
  static func main() throws {
    guard let test = ProcessInfo.processInfo.environment["HARU_TEST_DIR"],
      test.contains("/haru-capture.")
    else { fatalError("Disposable root required") }
    let spans = Writing.spans("🌱 **한글** `[fake](https://example.org)`")
    precondition(spans.map(\.kind) == ["strong", "inlineCode"])
    precondition(spans.first?.range == NSRange(location: 3, length: 6))
    precondition(Storage.outline("🌱\n## Title").first?.offset == 3)
    let titles = try TaskAccess.titles("- First\n- Second")
    precondition(titles == ["First", "Second"])
    let draft = CaptureDraft(body: "내일 전화 !1\n일정", destination: .tasks, parse: true)
    let preview = try CapturePlan.preview(draft.body)
    precondition(preview?.suggestion == .tasks)
    let inbox = CaptureQueue(kind: .tasks, name: "inbox")
    let token = try inbox.save(draft)
    let loaded = try inbox.read(token)
    precondition(loaded == draft)
    let first = try loaded.commit(.tasks, as: Todo.self)
    let retry = try loaded.commit(.tasks, as: Todo.self)
    precondition(
      first.id == retry.id && first.revision == 1 && first.title == "전화" && first.priority == 3)
    try inbox.remove(token)
    let privateQueue = CaptureQueue(kind: .journal, name: "inbox")
    let moment = CaptureDraft(body: "Private Journal text", destination: .journal)
    let privateToken = try privateQueue.save(moment)
    let pending = try inbox.list()
    precondition(pending.isEmpty)
    let entry = try moment.commit(.journal, as: Entry.self)
    precondition(entry.body == moment.body)
    try privateQueue.remove(privateToken)
    var note = CaptureDraft(body: "source", url: "https://example.com", destination: .notes)
    try note.attach(Data([1, 2, 3]), "test.png")
    let created = try note.commit(.notes, as: Note.self)
    precondition(
      created.body.contains("haru-file:") && created.body.contains("https://example.com"))
    let add = CaptureDraft(
      body: "before", destination: .notes, append: created.id, revision: created.revision,
      prepend: true)
    _ = try add.commit(.notes, as: Note.self)
    let appended = try add.commit(.notes, as: Note.self)
    precondition(appended.revision == 2 && appended.body.hasPrefix("before\nsource"))
    print("PASS capture bridge, isolation, source, media and idempotent prepend")
  }
}
