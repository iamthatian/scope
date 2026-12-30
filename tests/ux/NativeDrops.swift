// Opt-in macOS integration test. Posts system mouse input to a disposable
// foreground window. Run only on an idle desktop. Never capture other windows.
import AppKit
import ScreenCaptureKit
import SwiftUI
@testable import HaruBench

@available(macOS 14.4, *)
private final class Samples: NSObject, SCStreamOutput, @unchecked Sendable {
  let queue = DispatchQueue(label: "haru.fixture.frames")
  private var frames = [(Double, UInt64)]()
  private let region: CGRect
  private let scale: Double = {
    var t = mach_timebase_info_data_t()
    mach_timebase_info(&t)
    return Double(t.numer) / Double(t.denom) / 1e9
  }()

  init(_ region: CGRect) { self.region = region }

  @MainActor func start(_ window: NSWindow) async throws -> SCStream {
    let content = try await SCShareableContent.currentProcess
    let own = content.windows.first { $0.windowID == window.windowNumber }!
    let config = SCStreamConfiguration()
    config.width = Int(window.frame.width)
    config.height = Int(window.frame.height)
    config.showsCursor = false
    config.minimumFrameInterval = .zero
    config.pixelFormat = kCVPixelFormatType_32BGRA
    let capture = SCStream(filter: SCContentFilter(desktopIndependentWindow: own),
      configuration: config, delegate: nil)
    try capture.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    try await capture.startCapture()
    return capture
  }

  func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
    guard let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
      as? [[SCStreamFrameInfo: Any]])?.first,
      info[.status] as? Int == SCFrameStatus.complete.rawValue,
      let stamp = info[.displayTime] as? UInt64, let buffer = sample.imageBuffer,
      CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let base = CVPixelBufferGetBaseAddress(buffer)!
    let height = CVPixelBufferGetHeight(buffer)
    guard Int(region.maxY) <= height, Int(region.maxX) <= CVPixelBufferGetWidth(buffer),
      region.minX >= 0, region.minY >= 0 else { return }
    var hash: UInt64 = 0
    for y in (height - Int(region.maxY))..<(height - Int(region.minY)) {
      let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt32.self)
      for x in Int(region.minX)..<Int(region.maxX) { hash = hash &* 16777619 ^ UInt64(row[x]) }
    }
    frames.append((Double(stamp) * scale, hash))
  }

  func report(_ name: String, _ step: Int, down: Double, up: Double, hz: Int) -> Bool {
    let all = queue.sync { frames }
    guard let before = all.last(where: { $0.0 < down })?.1,
      all.contains(where: { $0.0 >= up }) else { fatalError("Missing capture samples") }
    let previous = all.last { $0.0 < up }!
    let hover = previous.1
    let next = all.first { $0.0 >= up }!
    let final = all.last!.1
    precondition(before != final, "No lasting visual change in the destination")
    let lastDifferent = all.lastIndex { $0.1 != final }!
    let stable = all[lastDifferent + 1].0
    let first = all.first { $0.0 >= up && $0.1 != hover }?.0
    let settled = max(0, (stable - up) * 1000)
    print("native", name, step, "hz", hz, "first", first.map { ($0 - up) * 1000 } ?? 0,
      "settled", settled, "already", stable <= up, "under", settled < 1000 / Double(hz),
      "captureGapMS", (next.0 - previous.0) * 1000, "stableRelativeMS", (stable - up) * 1000)
    fflush(stdout)
    return settled < 1000 / Double(hz)
  }
}

@main @MainActor enum NativeDrops {
  static func main() {
    guard #available(macOS 14.4, *), CGPreflightPostEventAccess(),
      ProcessInfo.processInfo.environment["HARU_NATIVE_MOUSE"] == "1",
      ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-interactions.") == true
      else { fatalError("Requires mouse opt-in, Accessibility access and a disposable library") }
    NSApplication.shared.setActivationPolicy(.regular)
    NSApp.finishLaunching()
    Task { @MainActor in
      do { try await run() }
      catch { print(error); exit(1) }
      exit(0)
    }
    NSApp.run()
  }

  // Deliver mouse-up independently of the main thread, including while AppKit
  // is in a nested tracking loop. Time zero is immediately before posting mouse-up.
  static func gesture(_ win: NSWindow, _ a: CGPoint, _ b: CGPoint) async -> (Double, Double) {
    let top = NSScreen.screens.first!.frame.height
    let start = win.convertPoint(toScreen: a), end = win.convertPoint(toScreen: b)
    let original = CGEvent(source: nil)!.location
    guard win.isVisible, NSEvent.pressedMouseButtons == 0 else {
      print("Mouse in use or window closed")
      exit(2)
    }
    for p in [start, end] {
      guard NSWindow.windowNumber(at: p, belowWindowWithWindowNumber: 0) == win.windowNumber else {
        print("Fixture obscured")
        exit(2)
      }
    }
    CGWarpMouseCursorPosition(CGPoint(x: start.x, y: top - start.y))
    try? await Task.sleep(for: .milliseconds(80))
    guard NSEvent.pressedMouseButtons == 0,
      NSWindow.windowNumber(at: start, belowWindowWithWindowNumber: 0) == win.windowNumber,
      NSWindow.windowNumber(at: end, belowWindowWithWindowNumber: 0) == win.windowNumber else {
      CGWarpMouseCursorPosition(original)
      print("Fixture no longer available")
      exit(2)
    }
    let hold = max(0, Int(ProcessInfo.processInfo.environment["HARU_DROP_HOLD_MS"] ?? "") ?? 430)
    let steps = min(120, max(2, Int(ProcessInfo.processInfo.environment["HARU_DROP_STEPS"] ?? "") ?? 11))
    let result = await Task.detached {
      var down = 0.0
      for i in 0...(steps + 1) {
        let f = min(1, Double(i)/Double(steps))
        let point = CGPoint(x: start.x + f*(end.x-start.x), y: top-start.y-f*(end.y-start.y))
        let event = CGEvent(mouseEventSource: nil,
          mouseType: i == 0 ? .leftMouseDown : i == steps + 1 ? .leftMouseUp : .leftMouseDragged,
          mouseCursorPosition: point, mouseButton: .left)!
        if i == 0 { event.setIntegerValueField(.mouseEventClickState, value: 1) }
        let timestamp = CACurrentMediaTime()
        event.post(tap: .cghidEventTap)
        if i == 0 { down = timestamp }
        if i == steps + 1 { return (down, timestamp) }
        try? await Task.sleep(for: .milliseconds(i == steps ? hold : 572 / steps))
      }
      fatalError()
    }.value
    try? await Task.sleep(for: .milliseconds(750))
    CGWarpMouseCursorPosition(original)
    return result
  }

  @available(macOS 14.4, *)
  static func run() async throws {
    let name = CommandLine.arguments[1]
    #if TASKS
    if CommandLine.arguments.last == "seed" {
      try TaskAccess.create((0..<UXWorkload.count).map {
        Todo(title: "Task \($0)", taskDate: TaskDate(.now, end: Date().addingTimeInterval(3600), timed: true), estimate: 60, revision: 1)
      })
      return
    }
    #endif
    let win = NSWindow(contentRect: NSRect(x: 50, y: 60, width: name == "list-calendar" ? 1300 : 1120, height: 730),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false
    win.level = .floating
    let a, b: CGPoint
    let region: CGRect
    #if TASKS
    let calendar = AppleCalendar()
    var expectedDay: Date?
    let defaults = UserDefaults.standard
    var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
    arguments["TaskSidebarVisible"] = true
    arguments["TaskSidebarWidth"] = 224.0
    arguments["TaskRightSidebarVisible"] = false
    defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
    defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    let w = TaskList()
    w.browse(.all)
    w.setGrouping("Priority")
    w.rightSidebarVisible = false
    let source = String(name.split(separator: "-")[0])
    w.layout = TaskLayout.allCases.first { $0.rawValue.lowercased() == source }!
    w.selected = nil
    if name.hasSuffix("-matrix") || name == "list-calendar" {
      let container = NSView(frame: win.contentView!.bounds)
      let left: NSView
      if source == "calendar" { left = NSHostingView(rootView: CalendarPanel(w: w, calendar: calendar, embedded: true)) }
      else { left = taskDesktop(w) }
      left.frame = CGRect(x: 0, y: 0, width: 700, height: container.bounds.height)
      container.addSubview(left)
      let right: NSView
      if name == "list-calendar" { right = NSHostingView(rootView: CalendarPanel(w: w, calendar: calendar, embedded: true)) }
      else { right = PriorityMatrix(w: w, open: { _ in }) }
      right.frame = CGRect(x: 700, y: 0, width: container.bounds.width - 700, height: container.bounds.height)
      container.addSubview(right)
      (right as? PriorityMatrix)?.update(BoardStyle())
      win.contentView = container
    } else if name == "calendar" {
      win.contentView = NSHostingView(rootView: CalendarPanel(w: w, calendar: calendar, embedded: true))
    } else { win.contentView = taskDesktop(w) }
    #else
    let w = Notebook()
    let note = Note(board: ["c0": BoardCard(text: "Example", x: 200, y: 200)], title: "Drag", revision: 1)
    try Storage.write(note)
    w.reload()
    win.contentView = NSHostingView(rootView: NoteBoard(w: w, id: note.id, embedded: true))
    #endif
    NSApp.activate(ignoringOtherApps: true)
    win.makeKeyAndOrderFront(nil)
    win.orderFrontRegardless()
    try await Task.sleep(for: .milliseconds(650))
    #if TASKS
    switch name {
    case "list-matrix", "board-matrix", "calendar-matrix":
      if source == "calendar" {
        calendar.span = .week
        try await Task.sleep(for: .milliseconds(450))
        let day = calendar.days.firstIndex { Calendar.current.isDateInToday($0) }!
        a = CGPoint(x: 54 + 97 * day, y: 623)
      } else {
        a = source == "list" ? CGPoint(x: 390, y: 544) : CGPoint(x: 634, y: 455)
      }
      b = CGPoint(x: 785, y: 635)
      region = CGRect(x: 725, y: 603, width: 156, height: 104)
    case "list-calendar":
      calendar.span = .week
      try await Task.sleep(for: .milliseconds(450))
      let day = calendar.days.firstIndex { Calendar.current.isDateInToday($0) }!
      a = CGPoint(x: 390, y: 544)
      let target = day == 1 ? 2 : 1
      expectedDay = calendar.days[target]
      b = CGPoint(x: 750 + 83 * target, y: 623)
      region = CGRect(x: b.x - 28, y: 611, width: 57, height: 23)
    case "board-column":
      a = CGPoint(x: 634, y: 455)
      b = CGPoint(x: 375, y: 554)
      region = CGRect(x: 292, y: 592, width: 150, height: 34)
    case "list":
      a = CGPoint(x: 390, y: 544)
      b = CGPoint(x: 249, y: 591)
      region = CGRect(x: 290, y: 532, width: 130, height: 61)
    case "board":
      a = CGPoint(x: 634, y: 455)
      b = CGPoint(x: 615, y: 594)
      region = CGRect(x: 564, y: 598, width: 110, height: 30)
    case "matrix":
      a = CGPoint(x: 776, y: 418)
      b = CGPoint(x: 395, y: 556)
      region = CGRect(x: 276, y: 508, width: 146, height: 122)
    case "timeline":
      a = CGPoint(x: 717, y: 550)
      b = CGPoint(x: 801, y: 550)
      region = CGRect(x: 747, y: 535, width: 112, height: 30)
    case "calendar":
      calendar.span = .week
      try await Task.sleep(for: .milliseconds(450))
      let day = calendar.days.firstIndex { Calendar.current.isDateInToday($0) }!
      a = CGPoint(x: 73 + 158 * day, y: 623)
      expectedDay = calendar.days[day == 6 ? day - 1 : day + 1]
      b = CGPoint(x: Int(a.x) + (day == 6 ? -158 : 158), y: 623)
      region = CGRect(x: b.x - 42, y: 610, width: 94, height: 24)
    default: fatalError()
    }
    #else
    a = CGPoint(x: 326, y: 445)
    b = CGPoint(x: 416, y: 445)
    region = CGRect(x: 310, y: 400, width: 186, height: 43)
    #endif
    let samples = Samples(region)
    let stream = try await samples.start(win)
    let hz = win.screen!.maximumFramesPerSecond
    let count = Int(ProcessInfo.processInfo.environment["HARU_DROP_SAMPLES"] ?? "") ?? 6
    precondition(count > 0 && hz > 0)
    var misses = 0
    for step in 0..<count {
      try await Task.sleep(for: .milliseconds(550))
      let old = Dictionary(uniqueKeysWithValues: w.items.map { ($0.id, $0) })
      #if TASKS
      let order = name == "list" ? w.displayedRows.map(\.id) : []
      let board = name == "board" ? try w.boardProjection().cards.values.first { $0.count > 1 } : nil
      #endif
      let (down, up) = await gesture(win, a, b)
      let changed = w.items.filter { row in old[row.id]?.revision != row.revision }
      print("result", name, changed.map(\.title), w.error ?? "", w.items.count)
      fflush(stdout)
      guard !changed.isEmpty, w.error == nil else {
        print("No successful drop", name, step)
        exit(3)
      }
      #if TASKS
      switch name {
      case "list": precondition(w.displayedRows.first?.id == order[1])
      case "matrix", "list-matrix", "board-matrix", "calendar-matrix": precondition(changed.contains { w.plan.matrix[0].contains($0.id) })
      case "board":
        let next = try w.boardProjection().cards.values.first { $0.count > 1 }
        precondition(board != nil && next?.first?.id == board?[1].id)
        precondition(changed.contains { $0.boardRank != old[$0.id]?.boardRank })
      case "board-column":
        precondition(changed.contains { w.stage($0).id == "backlog" })
      case "calendar", "timeline", "list-calendar":
        precondition(changed.contains { row in
          guard let now = row.scheduledStart, let was = old[row.id]?.scheduledStart else { return false }
          if let expectedDay { return Calendar.current.isDate(now, inSameDayAs: expectedDay) }
          return !Calendar.current.isDate(now, inSameDayAs: was)
        })
      default: fatalError()
      }
      #else
      precondition(abs((w.item(note.id)?.board?["c0"]?.x ?? 0) - 290) < 2)
      #endif
      if !samples.report(name, step, down: down, up: up, hz: hz) { misses += 1 }
      w.reverseChange()
      #if TASKS
      if name == "list" { precondition(w.displayedRows.map(\.id) == order) }
      #else
      precondition(w.item(note.id)?.board?["c0"]?.x == 200)
      #endif
      precondition(w.error == nil)
    }
    try await stream.stopCapture()
    win.close()
    print(name, count - misses, "of", count, "below one frame")
    if misses > 0 && ProcessInfo.processInfo.environment["HARU_REQUIRE_FRAME"] == "1" { exit(4) }
  }
}
