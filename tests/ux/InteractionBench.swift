import AppKit
import SwiftUI

#if HARU_EVENT_MODULE
  @testable import HaruBench
#else
  @main @MainActor struct ViewBenchRunner {
    static func main() throws { try InteractionBench.main() }
  }
#endif
@MainActor struct InteractionBench {
  private static weak var root: NSView?
  private static weak var model: AppModel?

  #if TASKS
    private static let completedEvery = Int(ScaleBench.env["HARU_DENSE_COMPLETED_EVERY"] ?? "") ?? 0

    // Import in bulk so expensive per-item persistence does not limit fixture size.
    static func seedDense() throws {
      let project = CollectionRecord(kind: .project, name: "Dense project")
      let tags = (0..<8).map { CollectionRecord(kind: .tag, name: "Team \($0)") }
      let today = Calendar.current.startOfDay(for: Date())
      func insert(_ groups: [CollectionRecord], _ items: [Todo]) throws {
        let archive = LibraryArchive(domain: Kind.tasks, format: 1, groups: groups, items: items)
        let data = try JSONEncoder().encode(archive)
        let request = try Storage.Request(.tasks, .importArchive(data: String(decoding: data, as: UTF8.self)))
        _ = try Storage.perform(request, as: Todo.self)
      }
      try insert([project] + tags, [])
      for offset in stride(from: 0, to: UXWorkload.count, by: 2000) {
        var rows = [Todo]()
        for i in offset..<min(offset + 2000, UXWorkload.count) {
          var row = Todo(title: "Task \(i) · Review the next release with the design team",
                         body: String(repeating: "하루 👩🏽‍💻 café مرحبا world\n", count: 16))
          let due = today.addingTimeInterval(i % 2 == 0 ? -3600 : 172800)
          row.taskDate = TaskDate(due.addingTimeInterval(-86400), end: due, timed: true)
          row.priority = i % 4
          row.estimate = 15 * (1 + i % 8)
          row.effort = 1 + i % 3
          row.section = "Section \(i % 8)"
          row.collectionID = project.id
          row.tagIDs = [tags[i % 8].id, tags[(i + 3) % 8].id]
          if completedEvery > 0 && i % completedEvery == 0 { row.completed = today }
          rows.append(row)
        }
        try insert([], rows)
      }
    }
  #endif

  static func main() throws {
    precondition(ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-interactions.") == true)
    if CommandLine.arguments.last == "seed" {
      #if TASKS
        if (Int(ScaleBench.env["HARU_DENSE_SWITCH"] ?? "") ?? 0) > 0 {
          try seedDense()
          return
        }
      #endif
      if ScaleBench.env["HARU_SCALE"] == "1" || ScaleBench.env["HARU_EDITOR_SCROLL"] == "1" {
        try ScaleBench.seed()
      } else {
        try UXWorkload.seed()
      }
      return
    }
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    let cycles = Int(ProcessInfo.processInfo.environment["HARU_CYCLES"] ?? "") ?? 2
    precondition(cycles > 0)
    var retained = false
    for cycle in 1...cycles {
      autoreleasepool { exercise() }
      let deadline = Date(timeIntervalSinceNow: 1)
      while Date() < deadline {
        autoreleasepool {
          if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.02),
                                         inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
          NSApp.updateWindows()
        }
      }
      #if HARU_EVENT_MODULE
        TaskEvents.memory("closed-\(cycle)")
      #endif
      if root != nil || model != nil { retained = true }
      if let model { print("retained", Unmanaged.passUnretained(model).toOpaque()) }
      print("cycle \(cycle) hostReleased=\(root == nil) modelReleased=\(model == nil) MiB=\(footprint())")
      fflush(stdout)
    }
    if ProcessInfo.processInfo.environment["HARU_PROFILE_WAIT"] == "1" {
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 60))
    }
    precondition(!retained, "Window host or library remained alive after teardown")
  }

  static func footprint() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
    let status = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    precondition(status == KERN_SUCCESS)
    return Double(info.phys_footprint) / 1048576
  }

  static func gpu() -> UInt64 {
    var info = task_power_info_v2_data_t()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
    let status = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO_V2), $0, &count)
      }
    }
    return status == KERN_SUCCESS ? info.gpu_energy.task_gpu_utilisation : 0
  }

  // Compare equal output first, then time each algorithm without window layout.
  // Run with HARU_BENCH_DETAILS=1 to include these microbenchmarks.
  private static func detailBenchmarks(_ w: AppModel) {
    func sample(_ name: String, _ action: () -> Void) {
      action()
      let times = (0..<11).map { _ in
        autoreleasepool {
          let start = CACurrentMediaTime()
          action()
          return (CACurrentMediaTime() - start) * 1000
        }
      }.sorted()
      print(String(format: "%@ median=%.4f ms", name, times[5]))
    }
    let rows = w.visible
    let expected = rows.map(\.id)
    sample("visible cold") {
      w.invalidateRows()
      precondition(w.visible.map(\.id) == expected)
    }
    sample("visible warm") { precondition(w.visible.map(\.id) == expected) }
    w.tagFilter = "missing-tag"
    precondition(w.visible.isEmpty)
    w.tagFilter = nil
    precondition(w.visible.map(\.id) == expected)
    let font = NSFont.systemFont(ofSize: 16)
    let line = "☑ Fix the editor 한글 ة 👩🏽‍💻\n"
    let storage = NSMutableAttributedString(string: String(repeating: line, count: 2000))
    let length = line.utf16.count
    let offset = 1000 * length
    storage.addAttribute(RichRun.key("bold"), value: "1",
                         range: NSRange(location: offset - 2, length: length + 5))
    Formatting.paint(storage, base: font)
    for (position, count, replacement) in [(offset, 1, "☐"), (offset + 3, 0, "\n"),
                                            (offset + 3, 1, ""), (offset, 0, "abc\n☑ text\n")] {
      storage.replaceCharacters(in: NSRange(location: position, length: count), with: replacement)
      let copy = NSMutableAttributedString(attributedString: storage)
      Formatting.paint(copy, base: font)
      Formatting.paint(storage, base: font, changed: NSRange(location: position, length: replacement.utf16.count))
      precondition(storage.isEqual(to: copy), "Partial rich text repaint differs from full repaint")
    }
    sample("paint full") { Formatting.paint(storage, base: font) }
    sample("paint local") {
      Formatting.paint(storage, base: font, changed: NSRange(location: offset, length: 1))
    }

    #if TASKS
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
      let first = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1))!
      let days = (0..<31).map { calendar.date(byAdding: .day, value: $0, to: first)! }
      var tasks = rows
      for i in tasks.indices {
        let a = days[i % days.count], b = days[(i * 2) % days.count]
        tasks[i].taskDate = TaskDate(min(a,b), end: max(a,b), calendar: calendar)
        if i % 7 == 0 { tasks[i].completed = first }
        if i % 11 == 0 { tasks[i].trashed = true }
        if i % 13 == 0 { tasks[i].canceled = first }
      }
      func event(_ id: String, _ start: Date, _ end: Date) -> AppleCalendar.Appointment {
        .init(id: id, title: id, calendar: "", identifier: id, start: start, end: end,
              allDay: false, task: nil, calendarColor: nil)
      }
      let events = [event("DST", days[6], days[8]), event("zero", days[7], days[7]),
                    event("earlier", first.addingTimeInterval(-86400), days[1])]
      func scan() -> [[UUID]] {
        days.map { day in
          tasks.filter { task in
            guard !task.trashed, task.completed == nil, task.canceled == nil else { return false }
            return task.taskDate?.intersects(calendar.dateInterval(of: .day, for: day)!) == true
          }.map(\.id)
        }
      }
      func indexed() -> [[UUID]] {
        let index = CalendarDayIndex(tasks: tasks, events: events, days: days, year: true, calendar: calendar)
        precondition(index.events[days[7]]?.map(\.id) == ["DST", "zero"])
        precondition(index.events[days[8]] == nil && index.events[first]?.count == 1)
        precondition(index.monthCounts[first] == tasks.filter {
          !$0.trashed && $0.completed == nil && $0.canceled == nil
        }.count)
        return days.map { index.tasks[$0, default: []].map(\.id) }
      }
      let reference = scan()
      sample("calendar scan") { precondition(scan() == reference) }
      sample("calendar index") { precondition(indexed() == reference) }
    #elseif JOURNAL
      precondition(w.timelineMonths.flatMap(\.entries).map(\.id) == expected)
      w.journalID = "missing-journal"
      precondition(w.timelineMonths.isEmpty && w.scopedEntries.isEmpty)
      w.journalID = nil
      precondition(w.timelineMonths.flatMap(\.entries).map(\.id) == expected)
    #elseif NOTES
      w.group = "missing-folder"
      precondition(w.visible.isEmpty)
      w.group = ""
      precondition(w.visible.map(\.id) == expected)
    #endif
  }

  static func exercise() {
    let scale = ScaleBench.env["HARU_SCALE"] == "1" && ScaleBench.env["HARU_EDITOR_SCROLL"] != "1"
    let startLoad = CACurrentMediaTime()
    let w = AppModel()
    if scale {
      print("load", (CACurrentMediaTime()-startLoad)*1000, footprint())
      fflush(stdout)
    }
    model = w
    precondition(w.ready && w.items.count == UXWorkload.count, w.error ?? "Invalid fixture")
    #if TASKS
      let dense = Int(ScaleBench.env["HARU_DENSE_SWITCH"] ?? "") ?? 0
      w.browse(.all)
      if dense > 0 {
        if ScaleBench.env["HARU_DENSE_PROJECT"] == "1" {
          w.browse(group: w.catalog.groups(.project).first!.id)
        }
        w.listProperties = Set(TaskPropertyKey.allCases)
        w.boardProperties = Set(TaskPropertyKey.allCases)
        w.boardGrouping = "Section"
      }
      let coldList = dense > 0 && ScaleBench.env["HARU_COLD_LIST"] == "1"
      w.layout = coldList ? .matrix : .list
      w.selected = nil
    #elseif JOURNAL
      w.chooseMode(.timeline)
    #else
      w.gallery = false
    #endif
    let details = ProcessInfo.processInfo.environment["HARU_BENCH_DETAILS"] == "1"
    if details { detailBenchmarks(w) }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: scale ? 1560 : Product.width, height: 730),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    func measure(_ name: String, _ n: Int = 1, _ action: (Int) -> Void) {
      if scale {
        print("begin", name)
        fflush(stdout)
      }
      let memory = footprint(), start = clock(), g = gpu()
      var peak = memory
      let stages = ScaleBench.env["HARU_AUDIT"] == "1" && ["open", "selection", "resize"].contains(name)
      let inspectEditor = name == "open" && ScaleBench.env["HARU_EDITOR_OPEN"] == "1"
      var actionTimes = [Double](), layoutTimes = [Double](), displayTimes = [Double]()
      let times = (0..<n).map { i in
        autoreleasepool {
          if inspectEditor { HaruEditorStats.shared.reset() }
          let t = CACurrentMediaTime()
          action(i)
          let mutated = stages ? CACurrentMediaTime() : t
          window.contentView?.layoutSubtreeIfNeeded()
          let laidOut = stages ? CACurrentMediaTime() : t
          window.displayIfNeeded()
          CATransaction.flush()
          let flushed = CACurrentMediaTime()
          let ms = (flushed - t) * 1000
          if inspectEditor {
            // Read existing geometry after the clock stops. Asking TextKit for
            // fragments here could force layout that the first frame skipped.
            let stats = HaruEditorStats.shared.snapshot()
            @MainActor func inspect(_ view: NSView) {
              if let editor = view as? ListTextView, !editor.visibleRect.isEmpty {
                let width = editor.textContainer?.size.width ?? 0
                let fit = Double(stats.durationsNanoseconds["WritingView.sizeThatFits"] ?? 0) / 1e6
                let draw = Double(stats.durationsNanoseconds["draw"] ?? 0) / 1e6
                print(String(format: "editorOpen index=%d width=%.2f visibleHeight=%.2f fitMs=%.3f drawMs=%.3f",
                  i, width, editor.visibleRect.height, fit, draw),
                  "misses", stats.counters["sizeThatFits.cacheMisses"] ?? 0,
                  "hits", stats.counters["sizeThatFits.cacheHits"] ?? 0,
                  "viewportMeasurements", stats.counters["viewport.measurements"] ?? 0)
                return
              }
              for child in view.subviews { inspect(child) }
            }
            if let root = window.contentView { inspect(root) }
          }
          if stages {
            actionTimes.append((mutated - t) * 1000)
            layoutTimes.append((laidOut - mutated) * 1000)
            displayTimes.append((flushed - laidOut) * 1000)
          }
          #if TASKS
            // Check before yielding to the run loop so deferred mounting
            // cannot make the first Board look artificially fast.
            if name == "first Board", ScaleBench.env["HARU_BOARD_CONTROL_TEST"] == "scroll" {
              @MainActor func count(_ view: NSView) -> Int {
                if let face = view as? BoardFace.Face, !face.visibleRect.isEmpty {
                  let parts = face.accessibilityChildren() as? [NSAccessibilityElement] ?? []
                  precondition(parts.count > 4 && parts.last?.accessibilityRole() == .staticText)
                  precondition(parts.allSatisfy { !$0.accessibilityFrame().isEmpty })
                  return 1
                }
                return view.subviews.reduce(0) { $0 + count($1) }
              }
              let visible = count(window.contentView!)
              precondition(visible >= 4 && visible < 32)
              print("First flush native cards", visible)
            }
          #endif
          RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.017))
          peak = max(peak, footprint())
          return ms
        }
      }.sorted()
      let cpu = Double(clock() - start) * 1000 / Double(CLOCKS_PER_SEC * UInt(n))
      #if HARU_EVENT_MODULE
        TaskEvents.memory(name)
      #endif
      let end = gpu()
      if ScaleBench.env["HARU_AUDIT"] == "1" {
        print("budget", name, n, times.filter { $0 > 5 }.count, times.filter { $0 > 1000.0 / 120 }.count, times.filter { $0 > 1000.0 / 60 }.count)
      }
      if stages {
        // Independent percentiles, including synchronous work triggered by each call.
        func tail(_ samples: [Double]) -> Double { samples.sorted()[Int(ceil(0.95 * Double(n))) - 1] }
        print(String(format: "stages %@ p95 ms action=%.2f layout=%.2f displayFlush=%.2f",
                     name, tail(actionTimes), tail(layoutTimes), tail(displayTimes)))
      }
      let median = (times[(n - 1) / 2] + times[n / 2]) / 2
      let p95 = times[Int(ceil(0.95 * Double(n))) - 1]
      print(String(format: "%@ n=%d ms median=%.2f p95=%.2f max=%.2f cpu/op=%.2f MiB peak=%.1f delta=%+.1f gpu=%@",
                   name, n, median, p95, times.last!, cpu, peak, footprint()-memory,
                   end > g ? String(end-g) : "n/a"))
      fflush(stdout)
      precondition(w.error == nil, w.error ?? "")
    }
    measure("mount") { _ in
      #if TASKS
      let host = taskDesktop(w)
      #else
      let host = NSHostingView(rootView: Root(w: w))
      #endif
      root = host
      window.contentView = host
      window.orderBack(nil)
    }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    #if HARU_LIBRARY_CHECKS && (NOTES || JOURNAL)
      if ScaleBench.env["HARU_LIBRARY_CHECKS"] == "1" {
        NativeLibraryChecks.verify(w, window: window)
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        return
      }
    #endif
    #if TASKS
      if dense > 0 {
        let completed = completedEvery > 0 ? (UXWorkload.count - 1) / completedEvery + 1 : 0
        precondition(w.items.filter { $0.completed != nil }.count == completed)
        precondition(w.visible.count == UXWorkload.count - completed && w.items.allSatisfy { $0.estimate != nil && $0.date != nil })
        let sequence: [TaskLayout] = [.board, .matrix, .list, .matrix, .board, .list]
        func allViews(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(allViews) }
        func verifySurface(_ layout: TaskLayout) {
          let desktop = window.contentView as! TaskWindowContent
          let onScreen = allViews(desktop).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
          precondition(onScreen.filter { $0 is PaneNavigationBar }.count == 1)
          let surfaces = onScreen.filter { $0 is BoardRoot || $0 is TaskListTable || $0 is PriorityMatrix }
          precondition(surfaces.count == 1)
          switch layout {
          case .list:
            let list = surfaces[0] as! TaskListTable
            let scroll = list.subviews.compactMap { $0 as? NSScrollView }.first!
            let table = scroll.documentView as! NSTableView
            precondition(table.numberOfRows >= w.visible.count && table.rows(in: table.visibleRect).length > 0)
          case .matrix:
            let matrix = surfaces[0] as! PriorityMatrix
            precondition(matrix.documentView!.frame.height > matrix.bounds.height)
          case .board: precondition(surfaces[0] is BoardRoot)
          default: preconditionFailure()
          }
        }
        if coldList {
          measure("cold List") { _ in w.layout = .list }
          verifySurface(.list)
          window.orderOut(nil)
          window.contentView = nil
          window.close()
          return
        }
        for layout in sequence.prefix(3) {
          if layout == .board { precondition(w.boardCache == nil, "Board must start uncached") }
          measure("first " + layout.rawValue) { _ in w.layout = layout }
          verifySurface(layout)
          if layout == .board {
            precondition(w.boardCache?.value.cards.values.reduce(0) { $0 + $1.count } == UXWorkload.count)
          }
          RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        }
        if let check = ScaleBench.env["HARU_BOARD_CONTROL_TEST"] {
          w.layout = .board
          let foreground = ScaleBench.env["HARU_BOARD_FOREGROUND"] == "1"
          func pump(_ interval: TimeInterval) {
            let end = Date(timeIntervalSinceNow: interval)
            repeat {
              if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.005),
                                              inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
              NSApp.updateWindows()
            } while Date() < end
          }
          if foreground {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
          }
          pump(0.25)
          func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
          func pressPopoverControl(_ label: String) {
            func press(_ element: any NSAccessibilityProtocol) -> Bool {
              if element.accessibilityLabel() == label || element.accessibilityTitle() == label,
                 element.accessibilityPerformPress() { return true }
              for case let child as any NSAccessibilityProtocol in element.accessibilityChildren() ?? [] {
                if press(child) { return true }
              }
              return false
            }
            let deadline = Date().addingTimeInterval(1)
            repeat {
              pump(0.03)
              for panel in NSApp.windows where panel.isVisible && panel !== window {
                if let root = panel.contentView, press(root) { return }
              }
            } while Date() < deadline
            fatalError("Missing popover control " + label)
          }
          if check == "surfaces" || check == "surfaceActions" {
            let desktop = window.contentView as! TaskWindowContent
            let toolbar = allViews(desktop).compactMap { $0 as? PaneNavigationBar }.first!
            func visibleButton(_ name: String) -> NSButton {
              toolbar.subviews.compactMap { $0 as? NSButton }
                .first { !$0.isHidden && $0.accessibilityLabel() == name }!
            }
            if check == "surfaceActions" {
              window.makeKeyAndOrderFront(nil)
              pump(0.15)
              visibleButton("Display").performClick(nil)
              for mode in [TaskLayout.list, .matrix, .board, .matrix, .list, .board] {
                pressPopoverControl(mode.rawValue)
                pump(0.4)
                precondition(w.layout == mode)
                verifySurface(mode)
                print("PASS toolbar choice", mode)
              }
              w.layout = .list
              pump(0.2)
              let original = w.listProperties
              pressPopoverControl(TaskPropertyKey.priority.title)
              pump(0.15)
              precondition(w.listProperties == original.subtracting([.priority]))
              pressPopoverControl(TaskPropertyKey.priority.title)
              pump(0.15)
              precondition(w.listProperties == original)
              print("PASS List display settings and property round-trip")
              fflush(stdout)
              exit(0)
            }
            for mode in [TaskLayout.board, .list, .matrix] {
              w.layout = mode
              pump(0.1)
              print("checking layout", mode); fflush(stdout)
              verifySurface(mode)
              let button = visibleButton("Display")
              let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
              precondition(desktop.hitTest(point) === button)
              precondition(w.layout == mode)
            }
            let matrix = allViews(desktop).compactMap { $0 as? PriorityMatrix }.first!
            let document = matrix.documentView!
            let viewport = matrix.contentView
            for offset in [0.0, 0.6, 0.97, 0.0] {
              viewport.scroll(to: CGPoint(x: 0, y: offset * (document.bounds.height - viewport.bounds.height)))
              pump(0.12)
              let controls = views(document).compactMap { $0 as? NSButton }
                .filter { $0.accessibilityLabel()?.hasPrefix("Complete ") == true }
              print("scroll", offset, viewport.bounds, controls.count); fflush(stdout)
              precondition(!controls.isEmpty && controls.count < 100)
              let button = controls.first { $0.visibleRect.contains($0.bounds) && !$0.bounds.isEmpty }!
              let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
              precondition(desktop.hitTest(point) === button)
            }
            w.layout = .list
            pump(0.15)
            let table = allViews(desktop).compactMap { $0 as? TaskListTable }.first!
            let cell = views(table).compactMap { $0 as? AppKitTaskCell }.first { $0.visibleRect.contains($0.bounds) && !$0.bounds.isEmpty }!
            let hit = desktop.hitTest(cell.convert(CGPoint(x: 125, y: cell.bounds.midY), to: nil))
            precondition(hit === cell)
            precondition((cell.accessibilityChildren()?.count ?? 0) > 4)
            for surface in allViews(desktop) where surface is PaneNavigationBar || surface is TaskListTable ||
              surface is PriorityMatrix || surface is BoardRoot {
              precondition(!views(surface).contains { String(describing: type(of: $0)).contains("Hosting") })
            }
            print("PASS native toolbar, List, Matrix scrolling and hit testing")
            fflush(stdout)
            exit(0)
          }
          guard let card = views(window.contentView!).first(where: {
            $0 is HoverTarget && !$0.visibleRect.isEmpty && ($0.accessibilityChildren()?.count ?? 0) > 2 && $0.accessibilityChildren()?.first is NSAccessibilityElement &&
            ($0.accessibilityChildren()?[1] as? NSAccessibilityElement)?.accessibilityLabel()?.hasPrefix("Task ") == true
          }), let controls = card.accessibilityChildren() as? [NSAccessibilityElement],
            let task = w.items.first(where: { $0.name == controls[1].accessibilityLabel() }) else {
            fatalError("Expected an accessible native Board card")
          }
          precondition(controls.count > 2 && controls.allSatisfy { !$0.accessibilityFrame().isEmpty })
          let initial = task.completed
          let index = check == "complete" ? 0 : check == "open" ? 1 : 2
          let control = controls[index]
          let point = window.convertPoint(fromScreen: CGPoint(x: control.accessibilityFrame().midX, y: control.accessibilityFrame().midY))
          let hit = window.contentView?.hitTest(point)
          precondition(hit === card, "Board button must receive clicks")
          if check == "panes" {
            let desktop = window.contentView as! TaskWindowContent
            func boards() -> [BoardRoot] {
              allViews(desktop).compactMap { $0 as? BoardRoot }
                .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            }
            precondition(boards().count == 1)
            let first = boards()[0]
            print("Board frame", first.frame, "in", desktop.bounds)
            w.selected = task.id
            pump(0.4)
            precondition(w.showsTaskDetail && boards().isEmpty && w.secondPane == nil)
            w.selected = nil
            w.layout = .matrix
            pump(0.3)
            precondition(boards().isEmpty)
            w.layout = .board
            pump(0.3)
            precondition(boards().count == 1)
            let toolbar = allViews(desktop).compactMap { $0 as? PaneNavigationBar }.first!
            let display = toolbar.subviews.compactMap { $0 as? BoardButton }.first { $0.accessibilityLabel() == "Display" }!
            display.performClick(nil)
            pressPopoverControl("Columns")
            w.layout = .list
            pump(0.3)
            precondition(boards().isEmpty)
            print("PASS native Board, integrated details, matrix and settings popover")
            fflush(stdout)
            exit(0)
          }
          if check == "settings" {
            let settings = TaskDisplayController(send: w.applyDisplay)
            settings.apply(TaskDisplayConfiguration(w), animated: false)
            let items = views(settings.view).compactMap { $0 as? NSButton }
            let key = TaskPropertyKey.created
            let button = items.first { $0.accessibilityLabel() == key.title }!
            let original = w.boardProperties
            button.performClick(nil)
            precondition(original.symmetricDifference(w.boardProperties) == [key])
            button.performClick(nil)
            precondition(original == w.boardProperties)
            guard let strip = views(window.contentView!).compactMap({ $0 as? BoardStrip.Strip }).first,
              let add = views(strip).compactMap({ $0 as? NSButton }).first(where: {
                !$0.isHidden && $0.accessibilityLabel()?.hasPrefix("Add to ") == true
              }) else { fatalError("Missing Board add control") }
            add.performClick(nil)
            pump(0.2)
            precondition(views(strip).contains { $0 is BoardComposer && !$0.visibleRect.isEmpty })
            add.performClick(nil)
            pump(0.2)
            guard let board = strip.superview as? BoardRoot, let desktop = window.contentView as? TaskWindowContent,
              board.superview is PaneSurfaceHost
            else { fatalError("Board must be owned by its pane renderer host") }
            precondition(desktop.bounds.contains(board.convert(board.bounds, to: desktop)),
              "Board extends beyond window bounds")
            precondition(!views(board).contains { $0 is BoardComposer })
            w.boardLanes = "Priority"
            pump(0.2)
            precondition(views(strip).contains { $0 is NSTextField && !$0.visibleRect.isEmpty })
            w.hiddenBoardColumnIDs.insert(task.section ?? "")
            pump(0.2)
            strip.contentView.scroll(to: CGPoint(x: strip.documentView!.bounds.width - strip.contentSize.width, y: 0))
            strip.reflectScrolledClipView(strip.contentView)
            pump(0.2)
            guard let drawer = views(strip).compactMap({ $0 as? BoardHidden.Drawer }).first else { fatalError("Missing drawer") }
            views(drawer).compactMap { $0 as? BoardButton }
              .first { $0.title.hasPrefix(task.section ?? "") }!.performClick(nil)
            pump(0.2)
            precondition(!w.hiddenBoardColumnIDs.contains(task.section ?? ""))
            print("PASS native settings, composer, grouped lanes, hide and restore")
            fflush(stdout)
            exit(0)
          }
          if check == "scroll" {
            guard let stack = card.enclosingScrollView as? BoardRows.Stack,
              let strip = views(window.contentView!).compactMap({ $0 as? BoardStrip.Strip }).first
            else { fatalError("Expected both AppKit Board axes") }
            guard let board = strip.superview as? BoardRoot, let desktop = window.contentView as? TaskWindowContent,
              board.superview is PaneSurfaceHost
            else { fatalError("Board must be owned by its pane renderer host") }
            precondition(desktop.bounds.contains(board.convert(board.bounds, to: desktop)),
              "Board extends beyond window bounds")
            precondition(!views(board).contains { String(describing: type(of: $0)).contains("HostingView") },
              "Board must never host a SwiftUI subtree")
            func names(_ root: NSView) -> [String] {
              views(root).compactMap { view in
                guard view is BoardFace.Face, !view.visibleRect.isEmpty,
                  let children = view.accessibilityChildren() as? [NSAccessibilityElement], children.count > 1
                else { return nil }
                return children[1].accessibilityLabel()
              }
            }
            func scroll(_ view: NSScrollView, _ x: CGFloat, _ y: CGFloat) {
              view.contentView.scroll(to: CGPoint(x: x, y: y))
              view.reflectScrolledClipView(view.contentView)
              pump(0.12)
            }
            let top = names(stack)
            precondition(!top.isEmpty && top.count < 12)
            scroll(stack, 0, 950)
            let middle = names(stack)
            precondition(!middle.isEmpty && Set(top).isDisjoint(with: middle))
            let y = stack.contentView.bounds.minY
            let end = strip.documentView!.bounds.width - strip.contentSize.width
            precondition(end > 0)
            scroll(strip, end, 0)
            precondition(!names(strip).isEmpty)
            w.layout = .matrix
            pump(0.1)
            w.layout = .board
            pump(0.1)
            precondition(abs(strip.contentView.bounds.minX - end) < 1)
            scroll(strip, 0, 0)
            guard let restored = views(strip).compactMap({ $0 as? BoardRows.Stack }).first(where: {
              Set(names($0)) == Set(middle)
            }) else { fatalError("Expected restored rows") }
            precondition(abs(restored.contentView.bounds.minY - y) < 1)
            scroll(restored, 0, 0)
            precondition(Set(names(restored)) == Set(top))
            print("PASS native Board scroll", top.count, "cards", end, "horizontal", y, "vertical")
            fflush(stdout)
            exit(0)
          }
          if check == "drag" {
            guard let entry = MacDragController.shared.hitTestEntry(in: window, windowPoint: point) else {
              fatalError("Missing Board drag source")
            }
            precondition(entry.view === card, "Only the visible card should initiate this drag")
            precondition(entry.payload() == task.referenceText, "Drag must reference the displayed task")
            _ = entry.preview()
            entry.onBegin()
            precondition(DragSessionCoordinator.shared.activeTaskIDs == [task.id])
            entry.onEnd(false)
            precondition(DragSessionCoordinator.shared.activeTaskIDs.isEmpty)
            print("PASS native Board drag")
            fflush(stdout)
            exit(0)
          }
          let windows = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
          if check == "open" {
            precondition(control.accessibilityPerformPress())
          } else if check == "menu" {
            let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
              context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            if foreground { NSApp.sendEvent(event) } else { card.rightMouseDown(with: event) }
          } else if check == "actions" {
            precondition(card.accessibilityPerformShowMenu())
          } else {
            let sequence: [NSEvent.EventType] = foreground ? [.leftMouseUp, .leftMouseDown] : [.leftMouseDown, .leftMouseUp]
            for type in sequence {
              let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
              if foreground {
                if type == .leftMouseUp { NSApp.postEvent(event, atStart: true) }
                else { NSApp.sendEvent(event) }
              }
              else if type == .leftMouseDown { card.mouseDown(with: event) }
              else { card.mouseUp(with: event) }
            }
          }
          pump(0.4)
          if check == "complete" {
            precondition((w.item(task.id)?.completed == nil) != (initial == nil))
          } else if check == "open" {
            precondition(w.selected == task.id)
          } else {
            precondition(NSApp.windows.contains { $0.isVisible && !windows.contains(ObjectIdentifier($0)) }, "Expected the requested popover")
          }
          print("PASS native Board", check)
          fflush(stdout)
          exit(0)
        }
        var samples = [String: [Double]]()
        for _ in 0..<dense {
          for layout in sequence {
            autoreleasepool {
              let key = w.layout.rawValue + " → " + layout.rawValue
              let t = CACurrentMediaTime()
              w.layout = layout
              window.contentView?.layoutSubtreeIfNeeded()
              window.displayIfNeeded()
              CATransaction.flush()
              samples[key, default: []].append((CACurrentMediaTime() - t) * 1000)
              verifySurface(layout)
              RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
              precondition(w.layout == layout && w.error == nil)
            }
          }
        }
        for key in samples.keys.sorted() {
          let times = samples[key]!.sorted()
          print(String(format: "%@ n=%d ms p50=%.2f p95=%.2f max=%.2f under16=%d", key, dense,
                       (times[(dense-1)/2] + times[dense/2]) / 2, times[Int(ceil(0.95 * Double(dense))) - 1],
                       times.last!, times.filter { $0 < 16 }.count))
        }
        print("resident MiB", footprint())
        if ScaleBench.env["HARU_DENSE_CAPTURE"] == "1", let view = window.contentView {
          for layout in sequence.prefix(3) {
            w.layout = layout
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let file = URL(fileURLWithPath: ScaleBench.env["HARU_TEST_DIR"]!)
              .appendingPathComponent(layout.rawValue + ".png")
            try! bitmap.representation(using: .png, properties: [:])!.write(to: file)
          }
        }
        fflush(stdout)
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        return
      }
    #endif
    if scale {
      ScaleBench.exercise(w, window, measure)
      window.orderOut(nil)
      window.contentView = nil
      window.close()
      return
    }
    func scrolls(_ view: NSView) -> [NSScrollView] {
      if (view as? NSScrollView)?.documentView is NSOutlineView { return [] }
      let current = (view as? NSScrollView).map { [$0] } ?? []
      return current + view.subviews.flatMap { scrolls($0) }
    }
    func scroll(_ steps: Int = 32) {
      func range(_ scroll: NSScrollView) -> CGFloat {
        (scroll.documentView?.frame.height ?? 0) - scroll.contentSize.height
      }
      guard let list = scrolls(window.contentView!).max(by: { range($0) < range($1) }),
            let doc = list.documentView, doc.frame.height > list.contentSize.height else {
        precondition(ScaleBench.env["HARU_SCROLL_ONLY"] != "1" && ScaleBench.env["HARU_BOARD_ONLY"] != "1", "Missing scrollable content")
        print("no scrollable content")
        return
      }
      measure("scroll", steps) { i in
        let y = min(doc.frame.height - list.contentSize.height, CGFloat(i < steps / 2 ? i + 1 : steps - 1 - i) * 128)
        list.contentView.scroll(to: NSPoint(x: 0, y: y))
        list.reflectScrolledClipView(list.contentView)
      }
    }
    #if HARU_EVENT_MODULE
      if TaskEvents.env["HARU_BOARD_ONLY"] == "1" {
        measure("Board") { _ in w.layout = .board }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        precondition(w.layout == .board)
        scroll()
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        return
      }
    #endif
    #if !HARU_EVENT_MODULE
    if ScaleBench.env["HARU_AUDIT_COMPONENTS"] == "1" {
      #if TASKS
      typealias Face = AppKitTaskCell
      #else
      typealias Face = LibraryCell
      #endif
      func visibleFace(_ view: NSView) -> Face? {
        if let face = view as? Face, !face.visibleRect.isEmpty {
          #if TASKS
          return face
          #else
          // Month separators share the Journal cell class but do not own records.
          if let child = face.accessibilityChildren()?.last as? NSAccessibilityElement,
            child.accessibilityRole() == .button { return face }
          #endif
        }
        for child in view.subviews {
          if let face = visibleFace(child) { return face }
        }
        return nil
      }
      guard let face = visibleFace(window.contentView!) else { fatalError("Missing list cell") }
      measure("pickup", 40) { _ in
        #if TASKS
        precondition(face.benchmarkPreview() != nil)
        #else
        precondition(face.makeReferenceItem() != nil)
        #endif
      }
      if let scroll = face.enclosingScrollView {
        for rate: Float in [60,120] { ListDisplayAudit().run(scroll, window, hz: rate) }
      }
      let editor = NativeTextSystem.makeEditor()
      editor.frame = NSRect(x: 0, y: 0, width: 620, height: 500)
      editor.baseFont = NSFont.systemFont(ofSize: 16)
      editor.isRichText = true
      editor.loadRich(w.visible[0].body, runs: [], embeds: [])
      let original = editor.string.utf16.count
      measure("insert", 40) { i in
        editor.insertText("가", replacementRange: NSRange(location: original + i, length: 0))
        if let layout = editor.textLayoutManager { layout.ensureLayout(for: layout.documentRange) }
      }
      precondition(editor.string.utf16.count == original + 40)
      let pixels = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2048, pixelsHigh: 1536,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: pixels)
      NSColor.blue.setFill()
      NSRect(origin: .zero, size: pixels.size).fill()
      NSGraphicsContext.restoreGraphicsState()
      let jpeg = pixels.representation(using: .jpeg, properties: [.compressionFactor: 0.9])!
      measure("thumbnail", 40) { _ in precondition(ImagePreview.thumbnail(jpeg) != nil) }
      window.orderOut(nil)
      window.contentView = nil
      window.close()
      return
    }
    #endif
    let scrollEditor = ScaleBench.env["HARU_EDITOR_SCROLL"] == "1"
    if scrollEditor || ScaleBench.env["HARU_EDITOR_RESIZE"] == "1" {
      let fixture = scrollEditor ? w.visible.first(where: { $0.body.utf16.count >= 32768 }) : w.visible.first
      guard let record = fixture else { preconditionFailure("Missing editor fixture. Seed with HARU_EDITOR_SCROLL=1 for scrolling.") }
      #if JOURNAL
        w.selectEntry(record)
      #else
        w.selected = record.id
      #endif
      window.contentView?.layoutSubtreeIfNeeded()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
      @MainActor func visibleEditor(_ view: NSView) -> ListTextView? {
        if let editor = view as? ListTextView, !editor.visibleRect.isEmpty { return editor }
        for child in view.subviews {
          if let editor = visibleEditor(child) { return editor }
        }
        return nil
      }
      guard let editor = visibleEditor(window.contentView!) else { preconditionFailure("No visible editor") }
      let size = window.contentLayoutRect.size
      let original = editor.string
      precondition(!original.isEmpty)
      #if !HARU_EVENT_MODULE
      if scrollEditor {
        var parent = editor.enclosingScrollView
        while let scroll = parent, !scroll.hasVerticalScroller ||
          (scroll.documentView?.frame.height ?? 0) - scroll.contentSize.height < 2400 {
          parent = scroll.superview?.enclosingScrollView
        }
        guard let scroll = parent else { preconditionFailure("No scrollable editor") }
        let selection = editor.selectedRange()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        for rate: Float in [60, 120] {
          let audit = ListDisplayAudit()
          audit.run(scroll, window, hz: rate)
          guard !audit.costs.isEmpty else { print("unsupported display", rate); continue }
          precondition(audit.costs.count == 300 && audit.peak >= 2399 && abs(scroll.contentView.bounds.minY) < 1)
          precondition(editor.string.utf16.elementsEqual(original.utf16) && editor.selectedRange() == selection)
          precondition(w.selected == record.id && editor === visibleEditor(window.contentView!))
          print("editorScroll", rate, "p99", audit.costs.sorted()[296], "peak", audit.peak, "length", original.utf16.count)
        }
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        return
      }
      #endif
      editor.setSelectedRange((original as NSString).rangeOfComposedCharacterSequence(at: original.utf16.count / 2))
      let selection = editor.selectedRange()
      let width = editor.bounds.width
      let origin = editor.visibleRect.minY
      var peakShift: CGFloat = 0
      var widthDelta: CGFloat = 0
      measure("resize", 24) { i in
        peakShift = max(peakShift, abs(editor.visibleRect.minY - origin))
        widthDelta = max(widthDelta, abs(editor.bounds.width - width))
        // Shrink through the reading column cap so Journal also reflows.
        window.setContentSize(CGSize(width: size.width - CGFloat(min(i + 1, 23 - i)) * 20, height: size.height))
      }
      precondition(w.selected == record.id && editor === visibleEditor(window.contentView!))
      precondition(editor.string.utf16.elementsEqual(original.utf16) && editor.selectedRange() == selection)
      let drift = abs(editor.visibleRect.minY - origin)
      print("editorResize width", width, "widthDelta", widthDelta, "peakShift", max(peakShift, drift),
        "finalShift", drift, "length", original.utf16.count)
      precondition(widthDelta > 0 && abs(editor.bounds.width - width) < 1 && drift <= 1)
      window.orderOut(nil)
      window.contentView = nil
      window.close()
      return
    }
    if ScaleBench.env["HARU_OPEN_ONLY"] == "1" {
      let records = w.visible
      precondition(records.count >= 60)
      measure("open", 60) { i in
        #if JOURNAL
          w.selectEntry(records[i])
        #else
          w.selected = records[i].id
        #endif
        precondition(w.selected == records[i].id)
      }
      window.orderOut(nil)
      window.contentView = nil
      window.close()
      return
    }
    if ScaleBench.env["HARU_SCROLL_ONLY"] == "1" {
      // Cold traversal followed by the same path with previously visited rows.
      scroll(128)
      scroll(128)
      window.orderOut(nil)
      window.contentView = nil
      window.close()
      return
    }
    if ScaleBench.env["HARU_AUDIT"] == "1" {
      let size = window.contentLayoutRect.size
      scroll(100)
      measure("resize", 24) { i in
        window.setContentSize(CGSize(width: size.width + CGFloat(min(i + 1, 23 - i)) * 10, height: size.height))
      }
    } else { scroll() }
    measure("visible x10", 5) { _ in
      for _ in 0..<10 { precondition(w.visible.count == UXWorkload.count) }
    }
    let rows = w.visible
    precondition(rows.count >= 12)
    measure("open", 12) { i in
      #if JOURNAL
        w.selectEntry(rows[i])
      #else
        // Avoid modifier keys held in other apps changing the selection mode.
        w.selected = rows[i].id
      #endif
      precondition(w.selected == rows[i].id)
    }
    #if JOURNAL
      measure("return") { _ in w.browse(.all) }
    #elseif TASKS
      measure("return") { _ in w.selected = nil }
    #endif
    measure("selection", 10) { _ in w.toggleSelection(rows[0].id, in: rows) }
    w.endSelection()
    if details {
      measure("type to results", 5) { i in
        w.searchText = "needle\(103 + i)!"
        let deadline = Date(timeIntervalSinceNow: 5)
        while w.searchLoading && Date() < deadline {
          RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.002))
        }
        precondition(!w.searchLoading && !w.visible.isEmpty, "Missing typed search results")
      }
      w.searchText = ""
      precondition(w.visible.count == UXWorkload.count)
    }
    measure("palette", 4) { _ in w.openPalette(.search) }
    measure("search", 6) { i in w.query = i.isMultiple(of: 2) ? "needle103!" : "" }
    #if TASKS
      measure("complete", 6) { _ in
        let row = w.item(rows[0].id)!
        w.toggle(row)
        precondition((w.item(row.id)?.completed == nil) != (row.completed == nil))
      }
      w.selected = nil
      w.setGrouping("Priority")
      let section = w.sections.first!
      measure("fold", 8) { _ in
        let previous = w.isSectionFolded(section)
        w.toggleSectionFold(section)
        precondition(w.isSectionFolded(section) != previous)
      }
      w.setGrouping("None")
      for layout in [TaskLayout.board, .matrix, .calendar, .timeline, .list] {
        measure(layout.rawValue) { _ in w.layout = layout }
        precondition(w.layout == layout && w.selected == nil)
        if layout == .board || layout == .matrix {
          RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
          scroll()
        }
      }
      for scope in Scope.allCases { measure(scope.rawValue) { _ in w.browse(scope) } }
    #elseif NOTES
      measure("gallery") { _ in w.gallery = true }
      scroll()
      measure("sort", 6) { i in w.sort = i.isMultiple(of: 2) ? "title" : "recent" }
      measure("list") { _ in w.gallery = false }
      measure("whiteboard", 4) { _ in w.toggleBoard(w.selected!) }
    #else
      for mode in [JournalViewMode.calendar, .media, .maps, .timeline] {
        measure(mode.rawValue) { _ in w.chooseMode(mode) }
      }
    #endif
    measure("trash/back", 6) { i in w.browse(i.isMultiple(of: 2) ? .trash : .all) }
    window.orderOut(nil)
    window.contentView = nil
    window.close()
  }
}

#if !HARU_EVENT_MODULE
@MainActor private final class ListDisplayAudit: NSObject {
  var scroll: NSScrollView!
  var previous: Double?
  var gaps = [Double]()
  var costs = [Double]()
  var late = 0
  var peak: CGFloat = 0
  @objc func tick(_ link: CADisplayLink) {
    if let previous { gaps.append(1000 * (link.timestamp - previous)) }
    previous = link.timestamp
    let step = costs.count % 100
    let start = CACurrentMediaTime()
    scroll.contentView.scroll(to: CGPoint(x: 0, y: CGFloat(min(step+1,99-step))*48))
    scroll.reflectScrolledClipView(scroll.contentView)
    scroll.window?.contentView?.layoutSubtreeIfNeeded()
    scroll.window?.displayIfNeeded()
    CATransaction.flush()
    let end = CACurrentMediaTime()
    peak = max(peak, scroll.contentView.bounds.minY)
    costs.append(1000*(end-start))
    if end > link.targetTimestamp { late += 1 }
    if costs.count == 300 { link.invalidate() }
  }
  func run(_ view: NSScrollView, _ window: NSWindow, hz: Float) {
    guard Float(window.screen?.maximumFramesPerSecond ?? 60) >= hz else { return }
    scroll = view
    let link = window.displayLink(target: self, selector: #selector(tick))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: hz, maximum: hz, preferred: hz)
    link.add(to: .main, forMode: .common)
    let deadline = Date(timeIntervalSinceNow: 12)
    while costs.count < 300 && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
    link.invalidate()
    guard costs.count == 300 else { print("incomplete display", hz, costs.count); return }
    let median = gaps.sorted()[149]
    print("display", hz, "observed", 1000/median, "late", late, "gaps", gaps.filter { $0 > median*1.5 }.count, "p95", costs.sorted()[284])
  }
}
#endif
