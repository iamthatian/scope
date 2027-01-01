import AppKit
import SwiftUI
@testable import HaruBench

// Same app roots and FFI as bench-views.sh. Only delivery of packets and
// scheduling of the synthetic scroll gestures are controlled by the replay.
@main @MainActor struct SyncReplay {
  typealias Row = ScaleBench.Row
  static let account = "isolated-sync-benchmark"
  static let root = URL(fileURLWithPath: ScaleBench.env["HARU_TEST_DIR"] ?? "/")
  static let feed = root.appending(path: "feed.json")
  struct Feed: Codable {
    let batches: [[Storage.Packet]]
    let expected: [UUID: String]
  }

  static func seed() throws {
    try ScaleBench.seed(syncWorkload: true)
    _ = try DomainTransport(domain: Row.domain, account: account).bind()
    func peer(_ operation: HaruOperation) throws -> Storage.Reply<Row> {
      try Storage.perform(Storage.Request(benchmark: Row.domain, operation: operation, directory: root), as: Row.self)
    }
    _ = try peer(.syncBind(account: account))
    var batches = [[Storage.Packet]](), records = [Row]()
    for i in 0..<12 {
      let body = String(repeating: "Review handoff · 후속 작업 · café \(i)\n", count: 12)
      #if TASKS
      var row = Todo(title: "Follow up \(i)", body: body)
      row.priority = i % 4
      #elseif NOTES
      var row = Note(title: "Meeting notes \(i)", body: body)
      row.pinned = i.isMultiple(of: 3)
      #else
      let row = Entry(date: Date().addingTimeInterval(-Double(i)*300), body: body)
      #endif
      records.append(row)
    }
    for round in 0..<2 {
      for i in records.indices {
        if round == 1 { records[i].body += "Reviewed on second device \(i)." }
        records[i].revision += 1
        records[i].modified = Date()
        let data = try JSONEncoder().encode(records[i])
        _ = try peer(.save(data: String(decoding: data, as: UTF8.self), media: nil))
        if i % 2 == 1 {
          let packets = try peer(.syncPending(account: account)).records ?? []
          precondition(!packets.isEmpty)
          batches.append(packets)
          _ = try peer(.syncAck(account: account, names: packets.map(\.name)))
        }
      }
      if round == 0 { records = try peer(.load(version: nil)).rows! }
    }
    precondition(records.count == 12 && batches.count == 12)
    let expected = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.body) })
    try JSONEncoder().encode(Feed(batches: batches, expected: expected)).write(to: feed)
    print("seeded", Row.domain, UXWorkload.count, "packets", batches.flatMap { $0 }.count)
  }

  static func main() throws {
    precondition(root.path.hasPrefix("/tmp/haru-interactions.") && root.pathComponents.count >= 4)
    if CommandLine.arguments.last == "seed" { try seed(); return }
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    let start = CACurrentMediaTime()
    let w = AppModel()
    precondition(w.ready && w.items.count == UXWorkload.count, w.error ?? "bad fixture")
    #if TASKS
    w.browse(.all)
    w.layout = .list
    w.selected = nil
    #elseif NOTES
    w.gallery = false
    #else
    w.chooseMode(.timeline)
    #endif
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1560, height: 730),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    #if TASKS && HARU_TASK_DESKTOP
    window.contentView = taskDesktop(w)
    #else
    window.contentView = NSHostingView(rootView: Root(w: w))
    #endif
    window.orderBack(nil)
    func render() {
      window.contentView?.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      CATransaction.flush()
    }
    render()
    print("mount ms", (CACurrentMediaTime() - start)*1000, "visible", w.visible.count)
    fflush(stdout)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
    func lists(_ view: NSView) -> [NSScrollView] {
      (view as? NSScrollView).map { [$0] + $0.subviews.flatMap(lists) } ?? view.subviews.flatMap(lists)
    }
    func range(_ v: NSScrollView) -> CGFloat { (v.documentView?.frame.height ?? 0) - v.contentSize.height }
    let scroll = lists(window.contentView!).filter {
      !($0.documentView is NSOutlineView) && !$0.isHiddenOrHasHiddenAncestor && $0.visibleRect.height > 100 && $0.frame.width > 180
    }.max { range($0) < range($1) }!
    print("scroll", scroll.convert(scroll.bounds, to: nil), "range", range(scroll))
    fflush(stdout)
    precondition(range(scroll) > 6000 && w.visible.count > UXWorkload.count / 2)
    let stream = try JSONDecoder().decode(Feed.self, from: Data(contentsOf: feed))
    let bridge = DomainTransport(domain: Row.domain, account: account)
    let queue = DispatchQueue(label: "bench.remote", qos: .utility)
    let updates = Updates(w)
    for phase in ["quiet", "sync"] {
      let count = 96
      var publications = [Int]()
      var elapsed = [Double](), layout = [Double]()
      let cpu = clock()
      let begin = CACurrentMediaTime()
      for step in 0..<count {
        autoreleasepool {
          let published = updates.applied
          let tick = CACurrentMediaTime()
          if phase == "sync" && step % 24 == 2 {
            let index = step / 24 * 3
            queue.async {
              for (number, batch) in stream.batches[index..<(index + 3)].enumerated() {
                let t = CACurrentMediaTime()
                var changed = false
                for packet in batch {
                  if try! bridge.receive(packet).changed { changed = true }
                }
                precondition(changed)
                let committed = CACurrentMediaTime()
                DispatchQueue.main.sync { updates.report(t, committed, endFetch: number == 2) }
                Thread.sleep(forTimeInterval: 0.008)
              }
            }
          }
          let y = CGFloat(step < 48 ? step + 1 : 95 - step) * 96
          scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
          scroll.reflectScrolledClipView(scroll.contentView)
          render()
          layout.append((CACurrentMediaTime()-tick)*1000)
          RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.0167))
          elapsed.append((CACurrentMediaTime()-tick)*1000)
          if published != updates.applied { publications.append(step) }
        }
      }
      let duringScroll = updates.applied
      while phase == "sync" && updates.applied < 12 {
        precondition(CACurrentMediaTime()-begin < 180, "sync timeout")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
      }
      render()
      let seconds = CACurrentMediaTime()-begin
      let cpuMS = Double(clock()-cpu)*1000/Double(CLOCKS_PER_SEC)
      precondition(w.error == nil, w.error ?? "")
      if phase == "sync" {
        #if TASKS
        let reference = AppModel()
        reference.browse(.all)
        reference.layout = .list
        precondition(reference.error == nil && reference.plan.order == w.plan.order, "stale schedule")
        precondition(reference.visible.map(\.id) == w.visible.map(\.id), "stale visible rows")
        #endif
        precondition(w.items.count == UXWorkload.count + stream.expected.count)
        for (id, body) in stream.expected { precondition(w.item(id)?.body == body, "stale remote edit") }
      }
      #if HARU_ASYNC_TASK_SYNC
      let asynchronous = true
      #else
      let asynchronous = false
      #endif
      let data: [String: Any] = ["phase": phase, "asynchronous": asynchronous, "publications": publications, "duringScroll": duringScroll, "elapsed": elapsed, "layout": layout,
        "cpuMS": cpuMS, "seconds": seconds, "reload": updates.reload, "refresh": updates.refresh,
        "merge": updates.merge, "lag": updates.lag, "verified": phase == "sync" ? stream.expected.count : 0]
      print("RESULT", String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self))
      fflush(stdout)
    }
    #if NOTES && HARU_BATCHED_SYNC
    var ties = w.items
    for i in ties.indices {
      ties[i].modified = Date(timeIntervalSinceReferenceDate: Double((i * 53) % 31))
    }
    for rows in [w.items, ties] {
      for mode in ["recent", "oldest"] {
        let expected = try Storage.noteOrder(rows, mode: mode)
        precondition(Notebook.chronologicalOrder(rows, oldest: mode == "oldest") == expected)
      }
    }
    print("verified pinned, recent, oldest and timestamp ties")
    #endif
    #if HARU_ASYNC_TASK_SYNC
    // Verify the mounted table after the timed run. New rows replace the
    // old footer position, and an unchanged visible row must still highlight.
    guard let table = scroll.documentView as? NSTableView else { fatalError("missing task table") }
    let rows = w.visible
    precondition(table.numberOfRows == rows.count + 1)
    for index in [rows.count - stream.expected.count, rows.count - 1, rows.count] {
      let expectedHeight = table.delegate!.tableView!(table, heightOfRow: index)
      precondition(abs(table.rect(ofRow: index).height - expectedHeight) < 1, "stale row height")
    }
    func rowImage() -> Data {
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.10))
      render()
      let cell = table.view(atColumn: 0, row: 1, makeIfNecessary: false)!
      let image = cell.bitmapImageRepForCachingDisplay(in: cell.bounds)!
      cell.cacheDisplay(in: cell.bounds, to: image)
      return Data(bytes: image.bitmapData!, count: image.bytesPerRow * image.pixelsHigh)
    }
    // Check the renderer after timing so a fallback is visible in the replay log.
    func appKitCells() -> [NSView] {
      var cells = [NSView]()
      table.enumerateAvailableRowViews { row, _ in
        if let view = row.view(atColumn: 0) as? NSView, view.identifier?.rawValue == "appkit-task" {
          cells.append(view)
        }
      }
      return cells
    }
    let mounted = appKitCells().count
    print("mounted AppKit task cells", mounted)
    let original = rowImage()
    w.highlighted = rows[1].id
    let highlighted = rowImage()
    w.highlighted = nil
    precondition(original != highlighted && rowImage() != highlighted, "stale task highlight")
    print("verified mounted rows, footer geometry and highlight")
    if mounted > 0 && NSApp.isFullKeyboardAccessEnabled {
      // The window stays behind other apps. Deliver Tab only to this process.
      let tab = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!
      let cells = appKitCells()
      precondition(!cells.isEmpty)
      if cells.allSatisfy({ $0.acceptsFirstResponder }) {
        precondition(cells.allSatisfy { !($0.accessibilityChildren() ?? []).isEmpty })
        let row = table.view(atColumn: 0, row: 1, makeIfNecessary: false)!
        precondition(window.makeFirstResponder(row))
        let focused = rowImage()
        row.keyDown(with: tab)
        precondition(window.firstResponder === row && focused != rowImage(), "Tab failed to move row focus")
        print("verified Tab and native accessibility controls", cells.count)
      } else {
        NSApp.sendEvent(tab)
        precondition(cells.allSatisfy { cell in
          cell.subviews.contains { $0 is NSHostingView<AnyView> }
        }, "Tab failed to restore interactive rows")
        print("verified Tab restored live controls", cells.count)
      }
    }
    #endif
    window.close()
    #if HARU_ASYNC_TASK_SYNC
    // Outside both timed phases, exercise overlapping notifications and a
    // scope change while a versioned read is pending in the other pane.
    let model = AppModel()
    model.browse(.all)
    if model.secondPane == nil { model.toggleSplit() }
    let pane = model.secondPane!
    pane.browse(.inbox)
    let added = Todo(title: "Arrived during navigation")
    var remote = added
    remote.revision = 1
    let data = try JSONEncoder().encode(remote)
    _ = try Storage.perform(Storage.Request(.tasks,
      .save(data: String(decoding: data, as: UTF8.self), media: nil)), as: Todo.self)
    var finished = 0
    model.refreshFromSync { finished += 1 }
    Task { @MainActor in
      pane.browse(.today)
      pane.refreshFromSync { finished += 1 }
    }
    let deadline = Date().addingTimeInterval(10)
    while finished < 2 && Date() < deadline {
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    precondition(finished == 2 && model.error == nil && pane.error == nil)
    let fresh = AppModel()
    fresh.browse(.all)
    precondition(model.item(added.id) != nil && model.plan.order == fresh.plan.order)
    fresh.browse(.today)
    precondition(pane.plan.order == fresh.plan.order && pane.visible.map(\.id) == fresh.visible.map(\.id))
    // Changing project settings forces a full catalog load. Both schedules
    // must be derived using the incoming project settings.
    var project = model.catalog.groups(.project).first!
    project.sequential = project.sequential != true
    project.revision += 1
    let encoded = try JSONEncoder().encode(project)
    _ = try Storage.perform(Storage.Request(.tasks,
      .save(data: String(decoding: encoded, as: UTF8.self), media: nil)), as: CollectionRecord.self)
    model.refreshFromSync { finished += 1 }
    let catalogDeadline = Date().addingTimeInterval(15)
    while finished < 3 && Date() < catalogDeadline {
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    precondition(finished == 3 && model.error == nil && pane.error == nil)
    precondition(model.catalog.records.first { $0.id == project.id }?.sequential == project.sequential)
    let updated = AppModel()
    updated.browse(.all)
    precondition(model.plan.order == updated.plan.order && model.plan.blocked == updated.plan.blocked)
    updated.browse(.today)
    precondition(pane.plan.order == updated.plan.order && pane.plan.blocked == updated.plan.blocked)
    print("verified overlapping split-pane refresh and changed project settings")
    #endif
  }

  @MainActor final class Updates {
    let w: AppModel
    var applied = 0
    var reload = [Double](), refresh = [Double](), merge = [Double](), lag = [Double]()
    init(_ w: AppModel) { self.w = w }
    var pending = [Double]()
    #if HARU_BATCHED_SYNC
    // Exercise the production deadline and completion path. Do not post a
    // Darwin notification to other installed apps from this test process.
    lazy var presentation = SyncRefresh(notify: {}, report: { [weak self] problem in
      precondition(problem == nil)
      self?.publish()
    })
    #endif
    func report(_ start: Double, _ committed: Double, endFetch: Bool) {
      merge.append((committed - start)*1000)
      pending.append(committed)
      #if HARU_BATCHED_SYNC
      presentation.changed()
      if endFetch { presentation.finishFetch() }
      #else
      publish()
      #endif
    }
    func publish() {
      let t = CACurrentMediaTime()
      #if HARU_ASYNC_TASK_SYNC
      let batch = pending
      pending.removeAll()
      w.refreshFromSync { [self] in
        let end = CACurrentMediaTime()
        refresh.append((end-t)*1000)
        lag.append(contentsOf: batch.map { (end-$0)*1000 })
        applied += batch.count
      }
      reload.append((CACurrentMediaTime()-t)*1000)
      #else
      w.reload()
      let mid = CACurrentMediaTime()
      w.refresh()
      let end = CACurrentMediaTime()
      reload.append((mid-t)*1000)
      refresh.append((end-mid)*1000)
      lag.append(contentsOf: pending.map { (end-$0)*1000 })
      applied += pending.count
      pending.removeAll()
      #endif
    }
  }
}
