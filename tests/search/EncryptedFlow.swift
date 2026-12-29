import SwiftUI

#if NOTES
@_silgen_name("haru_notes_check")
#elseif TASKS
@_silgen_name("haru_tasks_check")
#else
@_silgen_name("haru_journal_check")
#endif
@MainActor public func checkSearch() async -> String {
  let name = Row.domain.rawValue
  guard let root = Storage.benchmarkRoot, root.lastPathComponent.hasPrefix("haru-devices.") else {
    return "FAIL \(name) fixture path"
  }
  defer { try? FileManager.default.removeItem(at: root) }
  var step = "save"
  do {
    let file = try Storage.Request(Row.domain, .load(version: nil)).path
    guard file.hasPrefix(root.path + "/"), try LibraryProtection.current(Row.domain) != nil
    else { throw CocoaError(.fileWriteNoPermission) }
    for i in 0..<110 {
      let body = "meeting \(i) " + (i == 0 ? "책을 읽었습니다 食べました 臺灣電腦 running encryptedcanary" : "")
      #if TASKS
      let row = Todo(title: "Task \(i)", body: body, revision: 1)
      #elseif NOTES
      let row = Note(title: "Note \(i)", body: body, revision: 1)
      #else
      let row = Entry(date: Date(), body: body, revision: 1)
      #endif
      try Storage.write(row)
    }
    step = "cipher"
    for suffix in ["", "-wal"] {
      if suffix != "" && !FileManager.default.fileExists(atPath: file + suffix) { continue }
      let data = try Data(contentsOf: URL(fileURLWithPath: file + suffix))
      guard !data.isEmpty, !data.starts(with: "SQLite format 3".utf8),
        data.range(of: Data("encryptedcanary".utf8)) == nil
      else { throw CocoaError(.fileReadCorruptFile) }
    }
    let w = AppModel()
    step = "reload \(w.items.count)"
    guard w.ready, w.items.count == 110 else { throw CocoaError(.fileReadCorruptFile) }
    for term in ["읽다", "食べる", "台湾电脑", "run", "meeting"] {
      w.searchText = term
      for expected in term == "meeting" ? [50,100,110] : [1] {
        if expected > 50 { w.loadMoreSearch() }
        for _ in 0..<1000 where w.searchLoading { try await Task.sleep(nanoseconds: 10_000_000) }
        let rows = w.visible
        step = "\(term) got \(rows.count) wanted \(expected) \(w.error ?? "")"
        guard !w.searchLoading, w.error == nil, rows.count == expected,
          w.hasMoreSearch == (term == "meeting" && expected < 110),
          Set(rows.map(\.id)).count == expected,
          let text = w.excerpt(rows[expected-1].id),
          ImageRenderer(content: text.frame(width: 280)).cgImage != nil
        else { throw CocoaError(.fileReadCorruptFile) }
      }
    }
    return "PASS \(name) SQLCipher save/reload + multilingual excerpts + 50/100/110"
  } catch { return "FAIL \(name) \(step) \(error)" }
}
