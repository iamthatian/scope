#if HARU_BENCH || (os(iOS) && DEBUG && (NOTES || JOURNAL || TASKS))
  import Foundation
  import QuartzCore
  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  @MainActor enum UXWorkload {
    static let count = max(250, min(100000, Int(ProcessInfo.processInfo.environment["HARU_BENCH_COUNT"] ?? "") ?? 250))
    static func seed() throws {
      for i in 0..<count {
        let sample = i % 10 == 0 ? "책을 읽었습니다 食べました 臺灣電腦 running " : ""
        let body = sample + String(repeating: "하루 👩🏽‍💻 café مرحبا world\n", count: 16) + " needle\(i)!"
        #if TASKS
          let row = Todo(title: "Task \(i)", body: body, revision: 1)
        #elseif NOTES
          let row = Note(title: "Note \(i)", body: body, revision: 1)
        #else
          let row = Entry(date: Date(), body: body, revision: 1)
        #endif
        try Storage.write(row)
      }
    }
    static func run(_ w: AppModel, output: (String) -> Void) throws {
      precondition(w.items.count == count)
      func measure(_ label: String, _ limit: Double, _ run: (Int) -> Void) {
        let samples = (0..<40).map { i -> Double in
          let t = CACurrentMediaTime()
          run(i)
          return (CACurrentMediaTime() - t) * 1000
        }.sorted()
        output(
          String(
            format: "%@ p50 %.2f ms p95 %.2f ms %@", label, samples[19], samples[37],
            samples[37] < limit ? "PASS" : "OVER TARGET"))
      }
      for term in ["읽다", "食べる", "台湾电脑", "run", "world"] {
        var filter = SearchFilter()
        filter.text = term
        filter.pageSize = 50
        let request = try Storage.Request(w.kind, .filter(filter: JSONEncoder().encode(filter)))
        var times = [Double]()
        for _ in 0..<20 {
          let start = CACurrentMediaTime()
          let reply = try Storage.perform(request, as: UUID.self)
          times.append((CACurrentMediaTime() - start) * 1000)
          let expected = min(50, term == "world" ? count : (count + 9) / 10)
          guard reply.rows?.count == expected, reply.snippets?.count == expected else {
            throw CocoaError(.fileReadCorruptFile)
          }
        }
        output(String(format: "Search %@, first page with excerpts p95 %.2f ms", term, times.sorted()[18]))
      }
      measure("Search + visible rows", 100) { i in
        w.query = "needle\(100 + i)!"
        precondition(w.visible.count == 1 && w.error == nil)
      }
      w.query = ""
      measure("Warm open + native text layout", 100) { i in
        let row = w.items[i]
        w.selected = row.id
        #if os(macOS)
          let view = NativeTextSystem.makeEditor()
          view.frame = NSRect(x: 0, y: 0, width: 620, height: 500)
          view.string = w.item(row.id)!.body
          view.refreshFormatting()
          if let layout = view.textLayoutManager { layout.ensureLayout(for: layout.documentRange) }
        #else
          let view = UITextView(frame: CGRect(x: 0, y: 0, width: 360, height: 340))
          view.font = .preferredFont(forTextStyle: .body)
          view.text = w.item(row.id)!.body
          Formatting.render(
            view.textStorage, base: view.font!,
            range: NSRange(location: 0, length: view.textStorage.length))
          view.layoutIfNeeded()
          precondition(
            view.sizeThatFits(CGSize(width: 360, height: CGFloat.greatestFiniteMagnitude)).height
              > 0)
        #endif
      }
      let id = w.items[0].id
      measure("Edit + durable save", 1000 / 60) { _ in
        var row = w.item(id)!
        row.body += "가"
        if let runs = row.richRuns {
          do { try row.setSemanticRuns(runs) }
          catch { preconditionFailure("V3 document conversion failed: \(error)") }
        }
        w.save(row)
        precondition(!w.hasDrafts && w.error == nil)
      }
      #if TASKS
        measure("Task toggle + reload", 1000 / 60) { _ in
          w.toggle(w.item(id)!)
          precondition(w.error == nil)
        }
        measure("Capture + reload", 1000 / 60) { i in
          w.create("New task \(i)")
          precondition(w.items.count == count + i + 1 && w.error == nil)
        }
      #endif

      // Build real Loro updates in a separate SQLite store. Only the transport
      // packets cross to the foreground library, exactly as in CloudSync.
      let domain = w.kind
      let peer = try Storage.directory("BenchmarkPeer").appending(path: domain.rawValue)
      try FileManager.default.createDirectory(at: peer, withIntermediateDirectories: true)
      func remote(_ operation: HaruOperation) -> Storage.Request {
        Storage.Request(benchmark: domain, operation: operation, directory: peer)
      }
      let account = "synthetic"
      let bind = try Storage.Request(domain, .syncBind(account: account))
      _ = try Storage.perform(bind, as: String.self)
      _ = try Storage.perform(remote(.syncBind(account: account)), as: String.self)
      for i in 0..<40 {
        #if TASKS
          let row = Todo(title: "Remote \(i)", body: "동기화", revision: 1)
        #elseif NOTES
          let row = Note(title: "Remote \(i)", body: "동기화", revision: 1)
        #else
          let row = Entry(date: Date(), body: "동기화 \(i)", revision: 1)
        #endif
        let data = String(decoding: try JSONEncoder().encode(row), as: UTF8.self)
        let save = remote(.save(data: data, media: nil))
        _ = try Storage.perform(save, as: String.self)
      }
      let packets = try Storage.perform(remote(.syncPending(account: account)), as: String.self).records ?? []
      precondition(packets.count == 40)
      let initial = w.items.count
      let worker = DispatchQueue(label: "Haru benchmark replication")
      let finished = DispatchGroup()
      let begin = DispatchSemaphore(value: 0)
      measure("Search during import", 100) { i in
        let packet = packets[i]
        worker.async(group: finished) {
          let request = try! Storage.Request(domain, .syncImport(account: account, name: packet.name, payload: packet.payload.base64EncodedString()))
          begin.signal()
          let reply = try! Storage.perform(request, as: String.self)
          precondition(reply.changed == true)
        }
        begin.wait()
        w.query = "needle\(100+i)!"
        precondition(w.visible.count == 1 && w.error == nil)
      }
      finished.wait()
      w.query = ""
      w.reload()
      precondition(w.items.count == initial + 40 && w.error == nil)
    }
  }
#endif
