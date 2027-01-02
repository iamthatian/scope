import AppKit
import SwiftUI
@testable import HaruBench

import ScreenCaptureKit

// Only subscribe to our fixture window. Keep WindowServer timestamps, never pixels.
@available(macOS 14.4, *)
private final class WindowFrames: NSObject, SCStreamOutput, @unchecked Sendable {
  private let queue = DispatchQueue(label: "bench.window.frames")
  private var stamps = [Double]()
  private var changed = [Double]()
  private var fingerprint: UInt64?
  private var dropFrames = [(Double, UInt64)]()
  private var dropRegion: CGRect?

  @MainActor func watchRows(_ rect: CGRect, window: NSWindow) {
    let sx = 560 / window.frame.width, sy = 365 / window.frame.height
    let region = CGRect(x: rect.minX * sx, y: (window.frame.height - rect.maxY) * sy,
      width: min(230, rect.width) * sx, height: rect.height * sy)
    queue.sync { dropRegion = region }
    start(window)
  }

  func reportDrop(_ step: Int, hover: Double, since start: Double) {
    let frames = queue.sync { dropFrames }
    guard let previous = frames.last(where: { $0.0 < start })?.1,
      let final = frames.last?.1, let lastChange = frames.lastIndex(where: { $0.1 != final }),
      frames.contains(where: { $0.0 >= hover && $0.1 != final }) ||
        frames.last(where: { $0.0 < hover })?.1 != final
    else { preconditionFailure("No display transition for drop \(step)") }
    let first = frames.first(where: { $0.0 >= start && $0.1 != previous })
    let settled = frames[lastChange + 1].0
    print("display", step, "first", ((first?.0 ?? start) - start)*1000,
      "settled", max(0, (settled - start)*1000), "already", settled <= start)
  }
  @MainActor private var stream: SCStream?
  @MainActor private var ready = false
  private let scale: Double = {
    var t = mach_timebase_info_data_t()
    mach_timebase_info(&t)
    return Double(t.numer) / Double(t.denom) / 1e9
  }()

  @MainActor func start(_ window: NSWindow) {
    let windowID = window.windowNumber
    Task { @MainActor in
      do {
        let content = try await SCShareableContent.currentProcess
        guard let own = content.windows.first(where: { $0.windowID == windowID }) else {
          fatalError("Fixture window unavailable")
        }
        let config = SCStreamConfiguration()
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.width = 560
        config.height = 365
        config.showsCursor = false
        config.minimumFrameInterval = .zero
        config.queueDepth = 5
        let capture = SCStream(filter: SCContentFilter(desktopIndependentWindow: own),
          configuration: config, delegate: nil)
        try capture.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        stream = capture
        try await capture.startCapture()
        ready = true
      } catch { fatalError("Window measurement failed: \(error)") }
    }
    let deadline = Date(timeIntervalSinceNow: 8)
    while !ready && Date() < deadline { TaskEvents.pump(0.01) }
    precondition(ready)
  }

  func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
    guard let info = (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
      as? [[SCStreamFrameInfo: Any]])?.first,
      info[.status] as? Int == SCFrameStatus.complete.rawValue,
      let time = info[.displayTime] as? UInt64 else { return }
    stamps.append(Double(time) * scale)
    // Ignore duplicate buffers, blinking insertion points and sidebar updates.
    guard let buffer = sampleBuffer.imageBuffer, CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard CVPixelBufferGetHeight(buffer) >= 285, CVPixelBufferGetWidth(buffer) >= 360,
      let base = CVPixelBufferGetBaseAddress(buffer) else { return }
    let strideBytes = CVPixelBufferGetBytesPerRow(buffer)
    var hash: UInt64 = 0
    if let region = dropRegion {
      let height = CVPixelBufferGetHeight(buffer)
      let width = CVPixelBufferGetWidth(buffer)
      for y in max(0, Int(region.minY))..<min(height, Int(region.maxY)) {
        let line = base.advanced(by: y * strideBytes).assumingMemoryBound(to: UInt32.self)
        for x in max(0, Int(region.minX))..<min(width, Int(region.maxX)) {
          hash = (hash &* 16777619) ^ UInt64(line[x])
        }
      }
      dropFrames.append((Double(time) * scale, hash))
    }
    for y in stride(from: 95, to: 285, by: 5) {
      let line = base.advanced(by: y * strideBytes).assumingMemoryBound(to: UInt64.self)
      for x in 60..<180 { hash = (hash &* 16777619) ^ line[x] }
    }
    if fingerprint != hash { changed.append(Double(time) * scale); fingerprint = hash }
  }

  @MainActor func finish(_ first: Double, _ last: Double, hz: Float) {
    TaskEvents.pump(0.12)
    ready = false
    Task { @MainActor in
      try? await stream?.stopCapture()
      try? stream?.removeStreamOutput(self, type: .screen)
      stream = nil
      ready = true
    }
    let deadline = Date(timeIntervalSinceNow: 3)
    while !ready && Date() < deadline { TaskEvents.pump(0.01) }
    precondition(ready)
    let raw = queue.sync { stamps.filter { $0 >= first && $0 < last }.count }
    print("window samples", raw)
    // Release samples are deliberately separated by idle periods.
    if queue.sync(execute: { dropRegion != nil }) { return }
    let frames = queue.sync { changed.filter { $0 >= first && $0 < last } }
    precondition(frames.count > 2, "No displayed window frames")
    let gaps = zip(frames.dropFirst(), frames).map { ($0 - $1) * 1000 }.sorted()
    let budget = 1000 / Double(hz)
    print(String(format: "displayed fps=%.2f frames=%d p95=%.2f worst=%.2f late=%d stalls=%d",
      Double(frames.count) / (last - first), frames.count, gaps[(gaps.count - 1) * 95 / 100],
      gaps.last!, gaps.filter { $0 > 1.5 * budget }.count, gaps.filter { $0 > 33.34 }.count))
  }
}

@main @MainActor struct TaskEvents {
  static let env = ProcessInfo.processInfo.environment
  static weak var activeGesture: FrameSweep?
  static weak var library: TaskList?
  static weak var host: NSView?
  static weak var mountedWindow: NSWindow?

  static func seedDense() throws {
    let now = Date()
    let tags = zip(["Design", "Blocked", "팀 회의", "Review"], ["blue", "orange", "green", "purple"])
      .map { CollectionRecord(kind: .tag, color: $1, name: $0) }
    var projects = [CollectionRecord]()
    for i in 0..<12 {
      var project = CollectionRecord(kind: .project, name: "Workspace \(i)",
        parentID: i % 3 == 0 ? nil : projects[i - 1].id)
      project.planning = ProjectPlan(milestones: [Milestone(name: "Winter release")])
      project.identifierPrefixes = ["BENCH\(i)"]
      project.showIdentifiers = true
      projects.append(project)
    }
    var items = [Todo]()
    for i in 0..<UXWorkload.count {
      let project = projects[(i / 5) % projects.count]
      var task = Todo(title: "Review launch checklist \(i) · 디자인 검토", body: "Task details and acceptance criteria")
      task.collectionID = project.id
      task.taskReference = TaskReference(namespace: project.id, number: i + 1)
      task.milestoneID = project.planning?.milestones.first?.id
      task.tagIDs = (0..<3).map { tags[(i + $0) % tags.count].id }
      task.status = Stage.standard[i % 5].id
      task.priority = 1 + (i / 5) % 3
      task.estimate = 15 * (1 + i % 8)
      task.effort = 1 + i % 5
      let start = now.addingTimeInterval(Double(i % 8) * 3600)
      task.taskDate = TaskDate(start, end: now.addingTimeInterval(Double(1 + i % 6) * 86400), timed: true)
      task.position = i
      if i % 5 != 0 { task.parentID = items[i % 5 == 2 ? i - 1 : i - i % 5].id.uuidString }
      if i % 5 == 4 { task.dependencies = [items[i - 1].id.uuidString] }
      items.append(task)
    }
    for archive in [
      LibraryArchive<Todo>(domain: .tasks, format: 1, groups: projects + tags, items: []),
      LibraryArchive(domain: .tasks, format: 1, groups: [], items: items)
    ] {
      let data = try JSONEncoder().encode(archive)
      let request = try Storage.Request(.tasks, .importArchive(data: String(decoding: data, as: UTF8.self)))
      _ = try Storage.perform(request, as: Todo.self)
    }
  }

  static func main() throws {
    precondition(env["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-interactions.") == true)
    if CommandLine.arguments.last == "seed" {
      if env["HARU_REPLAY"] == "1" { try InteractionBench.main() }
      else if env["HARU_PHASES"] == "sidebar" {
        var rows = (0..<UXWorkload.count).map { Todo(title: "Task \($0)", revision: 1) }
        let blockers = rows[1...30].map { $0.id.uuidString }
        rows[0].dependencies = blockers
        try TaskAccess.create(rows)
      }
      else if env["HARU_DENSE"] == "1" { try seedDense() }
      else if env["HARU_DATED"] == "1" {
        try TaskAccess.create((0..<UXWorkload.count).map {
          Todo(title: "Task \($0)", taskDate: TaskDate(.now, end: Date().addingTimeInterval(3600), timed: true), estimate: 60, revision: 1)
        })
      } else if env["HARU_TWO_GROUPS"] == "1" {
        try TaskAccess.create((0..<UXWorkload.count).map { i in
          var row = Todo(title: "Task \(i)", revision: 1)
          row.priority = i.isMultiple(of: 2) ? 3 : 1
          return row
        })
      } else {
        try UXWorkload.seed()
      }
      return
    }
    if env["HARU_REPLAY"] == "1" {
      try InteractionBench.main()
      return
    }
    if let value = env["HARU_TABLE"] {
      guard TaskTableBench.Mode(rawValue: value) != nil, env["HARU_PHASES"] == "scroll",
        env["HARU_INSPECTOR"] != "1" else { fatalError("Table benchmark requires wide scroll-only fixture") }
    }
    // The fixture must not inherit a previous runner's inspector or sidebar.
    // The argument domain is process-local and never rewrites saved preferences.
    let defaults = UserDefaults.standard
    var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
    arguments["TaskRightSidebarVisible"] = env["HARU_INSPECTOR"] == "1"
    arguments["TaskSidebarVisible"] = env["HARU_NAVIGATION"] != "0"
    arguments["TaskSidebarWidth"] = 224.0
    defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
    defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    for cycle in 1...max(1, Int(env["HARU_CYCLES"] ?? "") ?? 3) {
      autoreleasepool { exercise() }
      pump(1)
      print("cycle", cycle, "released", library == nil, host == nil, mountedWindow == nil)
      memory("closed-\(cycle)")
      if env["HARU_PRESSURE"] == "1" {
        print("returned", malloc_zone_pressure_relief(nil, 0))
        memory("relief")
      }
      precondition(library == nil && host == nil)
      // ScreenCaptureKit can hold the closed NSWindow beyond capture teardown.
      // Keep the strict window lifetime assertion in every unrecorded run.
      if env["HARU_DISPLAY"] != "1" { precondition(mountedWindow == nil) }
      else if let window = mountedWindow { precondition(!window.isVisible && window.contentView == nil) }
    }
  }

  static func sampleMemory() -> task_vm_info_data_t {
    var v = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: v) / 4)
    let status = withUnsafeMutablePointer(to: &v) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    precondition(status == KERN_SUCCESS)
    return v
  }

  static func graphicsMiB(_ v: task_vm_info_data_t) -> Double {
    Double(v.ledger_tag_graphics_footprint + v.ledger_tag_graphics_footprint_compressed) / 1048576
  }

  @discardableResult static func memory(_ phase: String = "") -> Double {
    let v = sampleMemory()
    let footprint = Double(v.phys_footprint) / 1048576
    if !phase.isEmpty {
      var stats = malloc_statistics_t()
      malloc_zone_statistics(nil, &stats)
      print(String(format: "mem %@ total=%.2f heap=%.2f reserved=%.2f graphics=%.2f compressed=%.2f internal=%.2f",
                   phase, footprint, Double(stats.size_in_use)/1048576, Double(stats.size_allocated)/1048576,
                   graphicsMiB(v), Double(v.compressed)/1048576, Double(v.internal)/1048576))
      fflush(stdout)
      if env["HARU_HEAP"] == "1" && phase.hasPrefix("closed") {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/heap")
        process.arguments = ["-sortBySize", String(getpid())]
        try! process.run()
        process.waitUntilExit()
      }
      if env["HARU_VM"] == "1" && phase.hasPrefix("closed") {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/vmmap")
        process.arguments = ["-summary", String(getpid())]
        try! process.run()
        process.waitUntilExit()
      }
    }
    return footprint
  }

  static func pump(_ seconds: Double) {
    let end = Date(timeIntervalSinceNow: seconds)
    repeat {
      autoreleasepool {
        if let e = NSApp.nextEvent(matching: .any, until: min(end, Date(timeIntervalSinceNow: 0.004)),
                                   inMode: .default, dequeue: true) {
          // Fixture wheel events go directly to the target scroll view. Ignore
          // unrelated trackpad momentum arriving in the window between clicks.
          if e.type != .scrollWheel {
            NSApp.sendEvent(e)
          } else if let sweep = activeGesture, e.window === sweep.list.window {
            sweep.observe(e)
            NSApp.sendEvent(e)
          }
        }
        NSApp.updateWindows()
      }
    } while Date() < end
  }

  static func click(_ window: NSWindow, _ point: NSPoint) {
    // Button tracking can consume the up event synchronously during mouseDown.
    for type in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
      let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
      if type == .leftMouseUp { NSApp.postEvent(event, atStart: true) }
      else { NSApp.sendEvent(event) }
    }
    pump(0.001)
  }

  static func scrolls(_ view: NSView) -> [NSScrollView] {
    guard !view.isHiddenOrHasHiddenAncestor else { return [] }
    // The navigation outline is also an NSTableView, but never a task list.
    if (view as? NSScrollView)?.documentView is NSOutlineView { return [] }
    let current = (view as? NSScrollView).map { [$0] } ?? []
    return current + view.subviews.flatMap { scrolls($0) }
  }

  static func measure(_ name: String, window: NSWindow, count: Int = 1, settle: Double = 0.3,
                      action: (Int) -> Void, verify: (Int) -> Void) {
    let initial = sampleMemory()
    let before = Double(initial.phys_footprint) / 1048576
    var peak = before
    var graphicsPeak = graphicsMiB(initial)
    func samplePeaks() {
      let v = sampleMemory()
      peak = max(peak, Double(v.phys_footprint) / 1048576)
      graphicsPeak = max(graphicsPeak, graphicsMiB(v))
    }
    let gpu = InteractionBench.gpu()
    let start = clock()
    let times = (0..<count).map { i in
      autoreleasepool {
        let t = CACurrentMediaTime()
        action(i)
        let dispatched = CACurrentMediaTime()
        NSApp.updateWindows()
        window.contentView!.layoutSubtreeIfNeeded()
        let laidOut = CACurrentMediaTime()
        window.displayIfNeeded()
        CATransaction.flush()
        let elapsed = (CACurrentMediaTime() - t) * 1000
        if name == "select" || name == "extendSelection" {
          print(String(format: "click index=%d dispatch=%.3f layout=%.3f display=%.3f total=%.3f",
            i, (dispatched-t)*1000, (laidOut-dispatched)*1000, elapsed-(laidOut-t)*1000, elapsed))
        }
        let deadline = Date(timeIntervalSinceNow: settle)
        repeat {
          samplePeaks()
          pump(0.008)
        } while Date() < deadline
        samplePeaks()
        verify(i)
        return elapsed
      }
    }.sorted()
    let cpu = Double(clock() - start) * 1000 / Double(CLOCKS_PER_SEC * UInt(count))
    let endGPU = InteractionBench.gpu()
    print(String(format: "action %@ n=%d median=%.2f p95=%.2f cpu/op=%.2f peak=%.2f rise=%.2f graphicsPeak=%.2f gpu=%@",
                 name, count, (times[(count-1)/2]+times[count/2])/2, times[Int(ceil(Double(count)*0.95))-1],
                 cpu, peak, peak-before, graphicsPeak, endGPU > gpu ? String(endGPU-gpu) : "n/a"))
    if name == "scroll" && env["HARU_LONG_SCROLL"] == "1" {
      print("samples", times.map { String(format: "%.4f", $0) }.joined(separator: ","))
    }
    memory(name)
  }

  // Drive a fixed-distance sweep from elapsed time. Delayed callbacks catch
  // up instead of quietly slowing the test down. Leave AppKit's display and
  // layout scheduling alone, including during momentum and row recycling.
  @MainActor final class FrameSweep: NSObject {
    let list: NSScrollView
    let horizontal: Bool
    var times = [Double]()
    var positions = [CGFloat]()
    // A sampled clip presentation layer is another pipeline checkpoint.
    // It does not establish how many frames the panel scanned out.
    private var clipSamples = [CGFloat]()
    private var wheelMS = [Double]()
    private var lateReturns = 0
    var start: Double?
    let momentum = TaskEvents.env["HARU_MOMENTUM"] == "1"
    let hardware = TaskEvents.env["HARU_TRACKPAD"] == "1"
    var coastEvents = 0
    var firstCoast: Double?
    var lastCoast: Double?

    func observe(_ event: NSEvent) {
      guard event.hasPreciseScrollingDeltas, !event.momentumPhase.isEmpty,
        (horizontal ? event.scrollingDeltaX : event.scrollingDeltaY) != 0 else { return }
      if firstCoast == nil { firstCoast = event.timestamp }
      lastCoast = event.timestamp
      coastEvents += 1
    }

    var sent = 0
    var distance = 0
    let fast = TaskEvents.env["HARU_FAST"] == "1"
    var position: CGFloat { horizontal ? list.documentVisibleRect.minX : list.documentVisibleRect.minY }

    init(_ list: NSScrollView, horizontal: Bool) {
      self.list = list
      self.horizontal = horizontal
    }

    @objc func tick(_ link: CADisplayLink) {
      let now = CACurrentMediaTime()
      if start == nil { start = now }
      let elapsed = now - start!
      times.append(now)
      positions.append(position)
      guard distance > 0, !hardware else { return }
      if let bounds = list.contentView.layer?.presentation()?.bounds {
        clipSamples.append(horizontal ? bounds.minX : bounds.minY)
      }
      let target: Int
      var coasting = false
      if momentum {
        // AppKit can discard synthetic phased wheel events that have no
        // hardware gesture. Replay a deterministic pixel velocity instead.
        let leg = min(4, Int(elapsed))
        let t = elapsed - Double(leg)
        coasting = t >= 0.2
        let progress = coasting ? 1 - 0.6 * pow((1 - t) / 0.8, 3) : t * 2
        target = leg == 4 ? 0 : Int((Double(distance) * (leg.isMultiple(of: 2) ? progress : 1 - progress)).rounded())
      } else {
        let phase = fast ? (elapsed * 2).truncatingRemainder(dividingBy: 2) : elapsed / 2
        target = elapsed >= 4 ? 0 : Int((Double(distance) * (1 - abs(phase - 1))).rounded())
      }
      let delta = Int32(sent - target)
      sent = target
      guard delta != 0 else { return }
      if coasting { coastEvents += 1 }
      let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
        wheel1: horizontal ? 0 : delta, wheel2: horizontal ? delta : 0, wheel3: 0)!
      list.scrollWheel(with: NSEvent(cgEvent: event)!)
      let end = CACurrentMediaTime()
      wheelMS.append((end - now) * 1000)
      if end > link.targetTimestamp { lateReturns += 1 }
    }

    func run(_ name: String, window: NSWindow, range: CGFloat) {
      let link = window.displayLink(target: self, selector: #selector(tick))
      let maximum = Float(window.screen?.maximumFramesPerSecond ?? 60)
      let hz = TaskEvents.env["HARU_HZ"].flatMap(Float.init) ?? maximum
      precondition(hz > 0 && hz <= maximum, "Requested cadence exceeds screen capability")
      link.preferredFrameRateRange = CAFrameRateRange(minimum: hz, maximum: hz, preferred: hz)
      let capture = TaskEvents.env["HARU_DISPLAY"] == "1"
      var meter: AnyObject?
      if capture {
        if #available(macOS 14.4, *) {
          let recorder = WindowFrames()
          recorder.start(window)
          meter = recorder
        } else { fatalError("Window measurement requires macOS 14.4") }
      }
      if hardware {
        window.title = "Flick \(horizontal ? "horizontally" : "vertically") in \(name) when prompted"
        print("Prepare to flick", name)
        fflush(stdout)
      }
      link.add(to: .main, forMode: .common)
      TaskEvents.pump(1)
      guard times.count > 10 else { fatalError("Display link inactive") }
      let idle = Double(times.count - 1) / (times.last! - times.first!)
      if hardware {
        window.title = "Flick now — \(name)"
        print("Flick now", name)
        fflush(stdout)
        TaskEvents.activeGesture = self
      }
      distance = Int(min(3000, range * 0.85))
      times.removeAll(keepingCapacity: true)
      positions.removeAll(keepingCapacity: true)
      start = nil
      let cpu = clock()
      let trackPointer = TaskEvents.env["HARU_HOVER"] == "1"
      var pointerSamples = 0, overList = 0
      let initial = TaskEvents.sampleMemory()
      let memory = initial.phys_footprint
      var peak = memory
      var graphics = TaskEvents.graphicsMiB(initial)
      var burst: (Double, Int, Bool)?
      let deadline = CACurrentMediaTime() + 8
      repeat {
        TaskEvents.pump(0.016)
        if trackPointer {
          pointerSamples += 1
          let point = list.convert(window.mouseLocationOutsideOfEventStream, from: nil)
          if list.bounds.contains(point) { overList += 1 }
        }
        let sample = TaskEvents.sampleMemory()
        peak = max(peak, sample.phys_footprint)
        graphics = max(graphics, TaskEvents.graphicsMiB(sample))
        if burst == nil, graphics > TaskEvents.graphicsMiB(initial) + 32 {
          burst = (CACurrentMediaTime() - (start ?? deadline - 8), NSApp.windows.filter(\.isVisible).count,
                   window.isKeyWindow)
        }
      } while (times.last ?? 0) - (times.first ?? 0) < 4 && CACurrentMediaTime() < deadline
      TaskEvents.activeGesture = nil
      link.invalidate()
      guard let first = times.first, let last = times.last, last - first >= 4 else { fatalError("Sweep interrupted") }
      let seconds = last - first
      let usage = Double(clock() - cpu) / Double(CLOCKS_PER_SEC) / seconds * 100
      if #available(macOS 14.4, *) { (meter as? WindowFrames)?.finish(first, last, hz: hz) }
      let gaps = zip(times.dropFirst(), times).map { ($0 - $1) * 1000 }.sorted()
      let moving = zip(positions.dropFirst(), positions).filter { $0 != $1 }.count
      if !wheelMS.isEmpty {
        let sorted = wheelMS.sorted()
        let clipChanges = zip(clipSamples.dropFirst(), clipSamples).filter { $0 != $1 }.count
        print(String(format: "pipeline clipSamples=%d clipChanges=%d wheelP95=%.3f wheelMax=%.3f lateReturns=%d",
          clipSamples.count, clipChanges, sorted[(sorted.count - 1) * 95 / 100], sorted.last!, lateReturns))
      }
      let travel = positions.max()! - positions.min()!
      let slow = gaps.filter { $0 > 1500 / idle }.count
      let stalls = gaps.filter { $0 > 33.34 }.count
      if hardware {
        precondition(coastEvents > 1 && travel > 30, "No trackpad momentum on target axis")
        print("trackpad events", coastEvents, "momentum span", lastCoast! - firstCoast!)
      } else if momentum {
        precondition(coastEvents > 0)
        print("deceleration events", coastEvents, "end offset", position - positions.first!)
      }
      if trackPointer { print("pointer over viewport", overList, "of", pointerSamples) }
      if let burst {
        print("graphics surge at", burst.0, "visible windows", burst.1, "key", burst.2)
      }
      print("frames", name, String(format: "hz=%.0f idle=%.1f fps=%.1f moving=%.1f p95=%.2f worst=%.2f slow=%d stalls=%d travel=%.0f cpu=%.1f peak=%.2f rise=%.2f graphicsPeak=%.2f",
        hz, idle, Double(gaps.count) / seconds, Double(moving) / seconds,
        gaps[Int(Double(gaps.count - 1) * 0.95)], gaps.last!, slow, stalls, travel, usage,
        Double(peak) / 1048576, Double(peak - memory) / 1048576, graphics))
      fflush(stdout)
      TaskEvents.pump(0.2)
      if hardware { return }
      if momentum { print("settled", position - positions.first!); fflush(stdout) }
      precondition(travel > CGFloat(distance) * 0.8 && abs(position - positions.first!) < 100)
    }
  }

  static func scroll(_ name: String, window: NSWindow, horizontal: Bool = false) {
    func range(_ view: NSScrollView) -> CGFloat {
      guard let doc = view.documentView else { return 0 }
      return horizontal ? doc.frame.width - view.contentSize.width : doc.frame.height - view.contentSize.height
    }
    // A previously visited list can remain mounted behind another layout.
    // Never let its long table win the range comparison for Board or Matrix.
    let candidates = scrolls(window.contentView!).filter { view in
      let listMode = name == "scroll" || name == "selected"
      if view.documentView is NSTableView { return listMode }
      return true
    }
    var list = candidates.max { range($0) < range($1) }!
    if let raw = env["HARU_TABLE"], let mode = TaskTableBench.Mode(rawValue: raw), let library {
      let control = TaskTableBench(library, mode: mode, frame: list.frame)
      list.superview!.replaceSubview(list, with: control)
      list = control
      window.displayIfNeeded()
    }
    if env["HARU_FRAMES"] == "1" {
      precondition(library?.rightSidebarVisible == (env["HARU_INSPECTOR"] == "1"))
      print("inspector", library?.rightSidebarVisible == true)
    }
    if name == "scroll" || name == "selected" {
      let expectedWidth: CGFloat = env["HARU_NAVIGATION"] == "0" ? 1120 : 895
      precondition(abs(list.contentSize.width - expectedWidth) < 2, "Unexpected Tasks viewport")
      if env["HARU_DENSE"] == "1", let table = list.documentView as? NSTableView {
        let heights = (1..<min(table.numberOfRows, 16)).map { table.rect(ofRow: $0).height }
        let count = directRows(table)
        print("renderer appkit native faces", count)
        fflush(stdout)
        precondition(count > 0, "Missing direct task cells")
        print("dense heights", heights)
        fflush(stdout)
        precondition(heights.allSatisfy { abs($0 - 34) < 2 }, "Nested rows must stay on one line")
      } else if env["HARU_INSPECTOR"] == "1", let table = list.documentView as? NSTableView {
        precondition(abs(table.rect(ofRow: 1).height - 34) < 2, "Inspector wrapped the single-line task")
      }
    }
    print("viewport", name, list.documentVisibleRect, "range", range(list))
    fflush(stdout)
    precondition(range(list) > (name == "board-x" || name == "calendar-y" ? 120 : 1800))
    if env["HARU_FRAMES"] == "1" {
      FrameSweep(list, horizontal: horizontal).run(name, window: window, range: range(list))
      return
    }
    func position() -> CGFloat {
      horizontal ? list.documentVisibleRect.minX : list.documentVisibleRect.minY
    }
    var last = position()
    let long = name == "scroll" && env["HARU_LONG_SCROLL"] == "1"
    let turn = long ? 64 : 14
    if long { precondition(range(list) > CGFloat(turn * 128)) }
    measure(name, window: window, count: long ? 120 : 24, settle: 0.017) { i in
      let pixels: Int32 = i < turn ? -128 : 128
      let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                          wheel1: horizontal ? 0 : pixels, wheel2: horizontal ? pixels : 0, wheel3: 0)!
      list.scrollWheel(with: NSEvent(cgEvent: event)!)
      let end = Date(timeIntervalSinceNow: 1)
      repeat { pump(0.001) } while position() == last && Date() < end
    } verify: { i in
      let next = position()
      if (next-last) * (i < turn ? 1 : -1) <= 0 { fatalError("Failed \(name) step \(i) from \(last) to \(next)") }
      last = next
    }
    pump(0.3)
    if env["HARU_TABLE"] != nil { TaskTableBench.verify(list) }
    if long { print("final offset", position()) }
  }

  static func directRows(_ table: NSTableView) -> Int {
    var count = 0
    table.enumerateAvailableRowViews { row, _ in
      guard let cell = row.view(atColumn: 0) as? AppKitTaskCell else { return }
      precondition(cell.subviews.allSatisfy { $0 is NSTextField }, "Hosted controls inside a task cell")
      count += 1
    }
    return count
  }

  static func accessory(_ w: TaskList, _ window: NSWindow) {
    let session = w.accessory.session(in: w)
    session.source = "scope.All"
    session.criteria = SearchFilter()
    w.highlighted = w.items.first { $0.dependencies?.count == 30 }!.id
    window.setContentSize(CGSize(width: 1120, height: 530))
    func panels(_ view: NSView) -> [TaskSidebarHost] {
      if let panel = view as? TaskSidebarHost { return [panel] }
      return view.subviews.flatMap(panels)
    }
    let panel = panels(window.contentView!).first { $0.shown == true }!
    func extent(_ view: NSScrollView) -> CGFloat {
      (view.documentView?.frame.height ?? 0) - view.contentSize.height
    }
    for page in SidebarPage.allCases {
      w.accessory.select(page, in: w)
      pump(0.4)
      let scroll = scrolls(panel).max { extent($0) < extent($1) }!
      print("sidebar", page, scroll.contentSize, extent(scroll))
      fflush(stdout)
      let step = min(96, Int(extent(scroll) / 14))
      precondition(step > 0)
      scroll.contentView.scroll(to: CGPoint(x: 0, y: step))
      pump(0.2)
      var last = scroll.documentVisibleRect.minY
      measure("sidebar-\(page)", window: window, count: 24, settle: 0.017) { i in
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
          wheel1: Int32(i < 12 ? -step : step), wheel2: 0, wheel3: 0)!
        scroll.scrollWheel(with: NSEvent(cgEvent: event)!)
        let limit = Date(timeIntervalSinceNow: 1)
        repeat { pump(0.001) } while scroll.documentVisibleRect.minY == last && Date() < limit
      } verify: { i in
        let y = scroll.documentVisibleRect.minY
        guard (y - last) * (i < 12 ? 1 : -1) > 0 else {
          fatalError("Sidebar wheel failed at step \(i) from \(last) to \(y)")
        }
        last = y
      }
      guard env["HARU_SCROLL_ONLY"] != "1" else { continue }
      scroll.contentView.scroll(to: .zero)
      pump(0.15)
      if page == .tasks {
        sidebarReorder(w, window, scroll.documentView as! NSTableView)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 680))
        pump(0.2)
        precondition(abs(scroll.documentVisibleRect.minY - 680) < 1)
      } else if page == .schedule {
        sidebarSchedule(w, panel)
        w.accessory.select(.tasks, in: w)
        pump(0.4)
        let restored = scrolls(panel).first { $0.documentView is NSTableView }!
        precondition(abs(restored.documentVisibleRect.minY - 680) < 1, "Lost sidebar offset after paging")
      }
    }
  }

  static func sidebarReorder(_ w: TaskList, _ window: NSWindow, _ table: NSTableView) {
    let query = w.accessory.session(in: w).query(for: w)
    let drag = DragSessionCoordinator.shared
    let rows = query.sections.flatMap(\.rows)
    precondition(rows.count == UXWorkload.count && directRows(table) > 0)
    let coordinator = table.dataSource as! TaskTableSurface.Coordinator
    let source = rows[3]
    let startCount = table.numberOfRows
    let first = coordinator.items.firstIndex(of: .task(0, rows[0].id))!
    let point = CGPoint(x: 100, y: table.rect(ofRow: first).minY + 4)
    let info = RowDrop(view: table, payload: source.referenceText, point: point)
    defer { info.draggingPasteboard.releaseGlobally() }
    for commit in [false, true] {
      let index = coordinator.items.firstIndex(of: .task(0, source.id))!
      let pickup = table.convert(CGPoint(x: 100, y: table.rect(ofRow: index).midY), to: nil)
      let entry = MacDragController.shared.hitTestEntry(in: window, windowPoint: pickup)!
      let payload = entry.payload()
      precondition(payload == source.referenceText && entry.preview().size.width > 0)
      entry.onBegin()
      drag.localPayload = payload
      precondition(drag.activeTaskIDs == [source.id] && drag.dragSourceKind == .listRow)
      pump(0.25)
      precondition(table.numberOfRows == startCount - 1)
      precondition(table.draggingEntered(info) == .move)
      pump(0.25)
      precondition(coordinator.items[first] == .insertionSlot)
      if commit {
        measure("sidebar-release", window: window, settle: 0.6) { _ in
          precondition(table.prepareForDragOperation(info) && table.performDragOperation(info))
          table.concludeDragOperation(info)
        } verify: { _ in
          precondition(query.sections.first?.rows.first?.id == source.id, "Reorder did not reach projection")
        }
      } else {
        table.draggingExited(info)
        entry.onEnd(false)
        pump(0.3)
        precondition(query.sections.first?.rows.first?.id == rows[0].id)
      }
      precondition(!drag.isDragging && table.numberOfRows == startCount && !coordinator.items.contains(.insertionSlot))
    }
  }

  static func sidebarSchedule(_ w: TaskList, _ panel: TaskSidebarHost) {
    let drag = DragSessionCoordinator.shared
    let row = w.visible.first!
    for hourly in [false, true] {
      let marker = Regions.shared.markers.allObjects.first {
        $0.isDescendant(of: panel) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
          && (hourly ? $0.bounds.height > 500 : $0.bounds.height < 50)
      }!
      var ancestor = marker.superview
      while let view = ancestor, view.registeredDraggedTypes.isEmpty { ancestor = view.superview }
      guard let receiver = ancestor, receiver.isDescendant(of: panel) else { fatalError("Missing Schedule receiver") }
      let rect = marker.bounds.intersection(marker.visibleRect)
      let info = RowDrop(view: marker, payload: row.referenceText, point: CGPoint(x: rect.midX, y: rect.midY))
      defer { info.draggingPasteboard.releaseGlobally() }
      if hourly {
        // Pick up the actual all-day row created by the first drop.
        let strip = scrolls(panel).first { $0.contentSize.height <= HaruMetrics.AccessorySidebar.allDayLimit }!
        let pickup = strip.convert(CGPoint(x: strip.bounds.midX, y: strip.bounds.midY), to: nil)
        let entry = MacDragController.shared.hitTestEntry(in: panel.window!, windowPoint: pickup)!
        precondition(entry.payload() == row.referenceText)
        entry.onBegin()
        precondition(drag.activeTaskIDs == [row.id])
      } else {
        let scope = DropPresentationID(windowID: panel.window!.windowNumber, paneID: ObjectIdentifier(w), surface: "list")
        drag.beginTaskDrag(ids: [row.id], sourceKind: .listRow, sourceScope: scope)
      }
      drag.localPayload = row.referenceText
      precondition(receiver.draggingEntered(info) == .move)
      pump(0.25)
      let result = receiver.draggingUpdated(info)
      precondition(result == .move && Regions.shared.current === marker)
      measure(hourly ? "sidebar-hourly" : "sidebar-all-day", window: panel.window!, settle: 0.6) { _ in
        precondition(receiver.performDragOperation(info))
        if drag.isDragging { drag.endDrag(committed: true) }
      } verify: { _ in
        precondition(w.item(row.id)?.taskDate?.timed == hourly && Regions.shared.current == nil)
      }
    }
  }

  static func interactions(_ w: TaskList, _ window: NSWindow) {
    if env["HARU_PHASES"] == "sidebar" { accessory(w, window); return }
    // Points in the 1120 × 730 macOS fixture, relative to the window bottom left.
    let phases = (env["HARU_PHASES"] ?? "select fold scroll timeline board").split(separator: " ").map(String.init)
    func clickCheckbox(row: Int = 1) {
      let list = scrolls(window.contentView!).first { $0.documentView is NSTableView }!
      let table = list.documentView as! NSTableView
      let rect = table.rect(ofRow: row)
      click(window, table.convert(CGPoint(x: 33, y: rect.midY), to: nil))
    }
    if phases.contains("continuous") || phases.contains("selectionScroll") {
      let list = scrolls(window.contentView!).max {
        ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
      }!
      let initial = list.documentVisibleRect
      let selecting = phases.contains("selectionScroll")
      if selecting {
        let first = w.displayedRows.first!.id
        click(window, CGPoint(x: 258, y: 578))
        pump(0.4)
        precondition(w.selection == [first])
        print("selection viewport", initial, list.documentVisibleRect)
        fflush(stdout)
        precondition(abs(list.documentVisibleRect.height - initial.height) < 1,
                     "Floating selection bar clipped the viewport")
      }
      func wheel(_ delta: Int32) {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                            wheel1: delta, wheel2: 0, wheel3: 0)!
        list.scrollWheel(with: NSEvent(cgEvent: event)!)
      }
      // Small continuous deltas exercise row crossings that large isolated
      // wheel steps miss. Count long input gaps separately from handler time.
      var gaps = [Double]()
      var last = CACurrentMediaTime()
      var position = initial.minY
      measure(selecting ? "selectionScroll" : "continuous", window: window, count: 96, settle: 0.008) { i in
        let now = CACurrentMediaTime()
        if i > 0 { gaps.append((now - last) * 1000) }
        last = now
        wheel(-6)
      } verify: { _ in
        let next = list.documentVisibleRect.minY
        precondition(next >= position, "Scroll jumped backwards")
        position = next
      }
      pump(0.3)
      print("cadence", gaps.sorted()[90], gaps.filter { $0 > 1000 / 60.0 }.count, position)
      fflush(stdout)
      precondition(position > initial.minY + 300)
      if selecting {
        guard let table = list.documentView as? NSTableView else { fatalError("Missing task table") }
        // A recycled checkbox must act on the currently visible task.
        let point = CGPoint(x: 258, y: 578)
        let row = table.row(at: table.convert(point, from: nil))
        let rows = w.displayedRows
        precondition(row > 2 && row <= rows.count)
        click(window, point)
        pump(0.3)
        precondition(w.selection == [rows[0].id, rows[row - 1].id], "Recycled checkbox used stale task")
        for _ in 0..<72 { wheel(-256); pump(0.025) }
        pump(0.4)
        let clearance = list.documentVisibleRect.maxY - table.rect(ofRow: table.numberOfRows - 2).maxY
        print("last task clearance", clearance)
        fflush(stdout)
        precondition(clearance >= 122, "Last row obscured by floating controls")
      }
    }
    if phases.contains("disclosures") {
      precondition(w.sections.count == 2)
      var table: NSTableView {
        let tables = scrolls(window.contentView!).compactMap { $0.documentView as? NSTableView }
        precondition(tables.count == 1, "Expected one visible task table")
        return tables[0]
      }
      // Fold both, reveal the first with the second still collapsed, then
      // restore the second and first. The second header moves as rows disappear.
      let sections = w.sections
      var hidden = Set<String>()
      for index in [0, 1, 0, 0, 1, 0] {
        let row = index == 0 ? 0 : 1
        let rect = table.rect(ofRow: row)
        let point = table.convert(NSPoint(x: 30, y: rect.maxY - 18), to: nil)
        click(window, point)
        pump(0.35)
        hidden.formSymmetricDifference([sections[index].id])
        let visible = sections.filter { !hidden.contains($0.id) }.flatMap { $0.rows.map(\.id) }
        precondition(w.foldedSections == hidden && w.displayedRows.map(\.id) == visible,
          "The wrong group changed visibility")
        precondition(table.numberOfRows == visible.count + 3, "Unexpected rows after disclosure")
      }
      print("paired disclosure checks passed")
    }
    if phases.contains("release") {
      w.browse(.today)
      w.setGrouping(nil)
      w.highlighted = nil
      pump(0.5)
      let table = scrolls(window.contentView!).compactMap { $0.documentView as? NSTableView }.first!
      func destination(_ view: NSView) -> NSView? {
        if !view.registeredDraggedTypes.isEmpty { return view }
        return view.subviews.compactMap(destination).first
      }
      let drag = DragSessionCoordinator.shared
      let first = table.numberOfRows - w.displayedRows.count - 1
      var capture: AnyObject?
      let captureStart = CACurrentMediaTime()
      if #available(macOS 14.4, *), env["HARU_FRAMES"] == "1" {
        let meter = WindowFrames()
        let rect = table.rect(ofRow: first).union(table.rect(ofRow: first + 1))
        meter.watchRows(table.convert(rect, to: nil), window: window)
        capture = meter
      }
      for step in 0..<12 {
        let rows = w.displayedRows
        let offset = step.isMultiple(of: 2) ? 1 : 8
        let moving = rows[offset]
        let normalHeight = table.rect(ofRow: first).height
        let source = table.view(atColumn: 0, row: first + offset, makeIfNecessary: true)!
        let target = destination(table.view(atColumn: 0, row: first, makeIfNecessary: true)!) ?? table
        let targetPoint = target === table
          ? CGPoint(x: 24, y: table.rect(ofRow: first).minY + 4)
          : CGPoint(x: 24, y: 4)
        let info = RowDrop(view: target, payload: moving.referenceText, point: targetPoint)
        defer { info.draggingPasteboard.releaseGlobally() }
        let hoverStart = CACurrentMediaTime()
        drag.beginTaskDrag(ids: [moving.id])
        #if !DROP_BASELINE
        drag.localPayload = moving.referenceText
        #endif
        precondition(target.draggingEntered(info).contains(.move))
        precondition(target.draggingUpdated(info).contains(.move))
        pump(0.35)
        let start = CACurrentMediaTime()
        precondition(target.prepareForDragOperation(info) && target.performDragOperation(info))
        target.concludeDragOperation(info)
        let accepted = CACurrentMediaTime()
        repeat {
          pump(0.0001)
          precondition(CACurrentMediaTime() - start < 5, w.error ?? "Missing reorder")
        } while w.displayedRows.first?.id != moving.id || drag.isDragging
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        let frame = CACurrentMediaTime()
        let reused = table.view(atColumn: 0, row: first, makeIfNecessary: false) === source
        let gap = table.rect(ofRow: first + 1).height - normalHeight
        #if !DROP_BASELINE
        precondition(reused && abs(gap) < 1, "Expected a live row move with no residual gap")
        #endif
        while w.item(moving.id)?.revision == moving.revision {
          pump(0.001)
          precondition(CACurrentMediaTime() - start < 5, w.error ?? "Missing commit")
        }
        print("drop", step, "accept", (accepted-start)*1000, "flush", (frame-start)*1000,
          "revision", (CACurrentMediaTime()-start)*1000, "reused", reused, "gap", gap)
        fflush(stdout)
        pump(0.3)
        if #available(macOS 14.4, *) { (capture as? WindowFrames)?.reportDrop(step, hover: hoverStart, since: start) }
        precondition(w.displayedRows.first?.id == moving.id)
        precondition(abs(table.rect(ofRow: first + 1).height - normalHeight) < 1)
        if step == 11 {
          w.reload()
          precondition(w.displayedRows.first?.id == moving.id)
          w.reverseChange()
          pump(0.2)
          precondition(w.displayedRows.map(\.id) == rows.map(\.id), "Undo must restore the exact order")
        }
      }
      if #available(macOS 14.4, *) {
        (capture as? WindowFrames)?.finish(captureStart, CACurrentMediaTime(), hz: 60)
      }
    }
    if phases.contains("table") {
      guard let table = scrolls(window.contentView!).compactMap({ $0.documentView as? NSTableView }).first
      else { fatalError("Missing Tasks table") }
      let rows = w.displayedRows
      let first = rows[0].id, second = rows[1].id
      func height(_ row: Int) -> CGFloat { table.rect(ofRow: row).height }
      func report(_ phase: String) {
        print(phase, table.numberOfRows, table.bounds.width, height(0), height(1), height(2),
          table.visibleRect, w.listOffset)
        fflush(stdout)
      }
      report("initial")
      precondition(table.numberOfRows == rows.count + 2)
      let wide = height(1)
      window.setContentSize(NSSize(width: 770, height: 730))
      pump(0.7)
      report("narrow")
      precondition(table.bounds.width < 600 && abs(height(1) - wide) < 2,
                   "Narrow task properties changed the single-line row height")
      window.setContentSize(NSSize(width: 1120, height: 730))
      pump(0.7)
      report("wide")
      precondition(abs(height(1) - wide) < 2)
      let drag = DragSessionCoordinator.shared
      let sectionID = w.sections.first { $0.rows.contains { $0.id == second } }?.id ?? "all"
      let scope = DropPresentationID(windowID: window.windowNumber, paneID: ObjectIdentifier(w), surface: "list")
      drag.beginTaskDrag(ids: [first], itemHeight: TaskRowMetrics.rowHeight, sourceKind: .listRow)
      drag.updateProposal(.taskDestination(TaskDropDestination(
        containerID: sectionID, parentID: w.item(second)?.parentID,
        beforeID: nil, afterID: second, depth: 0)), from: scope)
      pump(0.5)
      report("gap")
      precondition(abs(height(2) - TaskRowMetrics.rowHeight) < 2)
      precondition(table.view(atColumn: 0, row: 2, makeIfNecessary: true)?.identifier?.rawValue == "drag-insertion-slot")
      drag.cancelDrag()
      pump(0.5)
      report("cancel")
      precondition(abs(height(2) - wide) < 2)
      w.highlighted = rows.last!.id
      pump(0.6)
      report("jump")
      precondition(w.listOffset > 5500)
      w.highlighted = first
      pump(0.6)
      report("return")
      precondition(w.listOffset < 3)
      let leading = TaskLeadingLayout(showsPriority: w.listProperties.contains(.priority))
      let titlePoint = table.convert(
        CGPoint(x: leading.contentX(depth: 0) + 12, y: table.rect(ofRow: 1).midY), to: nil)
      click(window, titlePoint)
      let deadline = Date(timeIntervalSinceNow: 2)
      repeat { pump(0.05) } while !(window.firstResponder is NSTextView) && Date() < deadline
      guard w.editingRowID == first, let editor = window.firstResponder as? NSTextView else {
        fatalError("The recycled cell did not focus its editor")
      }
      editor.selectAll(nil)
      editor.insertText("Renamed after reuse", replacementRange: editor.selectedRange())
      pump(0.2)
      editor.insertNewline(nil)
      pump(0.6)
      precondition(w.editingRowID == nil && w.item(first)?.title == "Renamed after reuse")

      // Dispatch through the registered AppKit destination after reuse.
      func destination(_ view: NSView) -> NSView? {
        if !view.registeredDraggedTypes.isEmpty { return view }
        return view.subviews.compactMap(destination).first
      }
      guard table.view(atColumn: 0, row: 2, makeIfNecessary: true) != nil
      else { fatalError("Missing row for nesting test") }
      let target = destination(table) ?? table
      drag.beginTaskDrag(ids: [first], itemHeight: TaskRowMetrics.rowHeight, sourceKind: .listRow)
      drag.localPayload = rows[0].referenceText
      // Let the source row collapse so the target anchor reflects the live
      // layout the pointer will actually resolve against.
      pump(0.2)
      guard let targetRow = (0..<table.numberOfRows).first(where: { row in
        (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? AppKitTaskCell)?.task == second
      }) else { fatalError("Missing second task after source suppression") }
      let info = RowDrop(view: target, payload: rows[0].referenceText,
        point: CGPoint(x: 130, y: table.rect(ofRow: targetRow).minY + 19))
      defer { info.draggingPasteboard.releaseGlobally() }
      precondition(target.draggingEntered(info).contains(.move))
      precondition(target.draggingUpdated(info).contains(.move))
      pump(DragDropTuning.nestingDwell + 0.1)
      precondition(target.prepareForDragOperation(info) && target.performDragOperation(info))
      target.concludeDragOperation(info)
      pump(0.8)
      precondition(w.item(first)?.parentID == second.uuidString, "Drop did not nest the dragged task")
      print("table parity passed")
    }
    if phases.contains("edges") {
      let rows = w.displayedRows
      let first = rows.first!.id
      let last = rows.last!.id
      var list: NSScrollView {
        scrolls(window.contentView!).first { $0.documentView is NSTableView }!
      }
      func report(_ stage: String) {
        print(stage, list.documentVisibleRect, list.documentView!.frame.height, w.displayedRows.count)
        fflush(stdout)
      }
      report("initial")
      click(window, CGPoint(x: 255, y: 614))
      pump(0.6)
      report("folded")
      precondition(w.displayedRows.isEmpty && list.documentView!.frame.height < 900)
      click(window, CGPoint(x: 319, y: 578))
      pump(0.3)
      precondition(w.editingRowID == nil && w.selected == nil)
      click(window, CGPoint(x: 255, y: 614))
      pump(0.5)
      report("expanded")
      precondition(w.displayedRows.count == rows.count)
      w.highlighted = last
      pump(0.9)
      report("jump-end")
      precondition(list.documentVisibleRect.minY > 5500)
      w.highlighted = first
      pump(0.9)
      report("jump-start")
      precondition(list.documentVisibleRect.minY < 3)
      // Reach the boundary using actual wheel input in both directions.
      for sign: Int32 in [-1,1] {
        for _ in 0..<48 {
          let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                           wheel1: sign * 256, wheel2: 0, wheel3: 0)!
          list.scrollWheel(with: NSEvent(cgEvent: ev)!)
          pump(0.022)
        }
        pump(0.45)
        report("edge")
        if sign < 0 {
          precondition(abs(list.documentVisibleRect.maxY - list.documentView!.frame.height) < 3)
        } else { precondition(list.documentVisibleRect.minY < 3) }
      }
      click(window, CGPoint(x: 319, y: 578))
      pump(0.4)
      precondition(w.editingRowID == first)
      print("edge checks passed")
    }
    if phases.contains("nativeHabits") {
      let today = Calendar.current.startOfDay(for: Date())
      let days = (0..<7).map { Calendar.current.date(byAdding: .day, value: $0, to: today)! }
      let goal = HabitGoal(from: HabitGoal.dayKey(today), schedule: .weekly, target: 150, unit: .minutes)
      var record = CollectionRecord(habit: HabitDefinition(goals: [goal]), kind: .habit, name: "Exercise")
      let index = HabitIndex(w.catalog)
      let line = HabitLine(frame: CGRect(x: 24, y: 200, width: 670, height: 34))
      window.contentView!.addSubview(line)
      defer { line.removeFromSuperview() }
      func buttons() -> [NSButton] {
        line.layoutSubtreeIfNeeded()
        return line.subviews.compactMap { $0 as? NSButton }.filter { $0.title != record.name }
      }
      line.update(w, record, .grid(days, index))
      let grid = buttons()
      precondition(grid.count == 7 && grid[0].isEnabled && grid.dropFirst().allSatisfy { !$0.isEnabled })
      precondition(grid[1].frame.minX - grid[0].frame.minX == 42)
      line.update(w, record, .history(HabitGoal.dayKey(today), 30))
      precondition(buttons().isEmpty)
      precondition(line.subviews.contains { ($0 as? NSTextField)?.stringValue == "30 min" })
      record.habit?.paused = true
      let progress = index.progress(record, on: today)!
      line.update(w, record, .agenda(progress))
      precondition(buttons().count == 1 && !buttons()[0].isEnabled)
      precondition(buttons()[0].accessibilityLabel()?.contains(record.name) == true)
      print("native habit grid, history, paused and future controls passed")
    }
    if phases.contains("paletteResults") {
      w.openPalette(.command)
      pump(0.5)
      func results() -> NSTableView? {
        scrolls(window.contentView!).compactMap { $0.documentView as? NSTableView }
          .first { $0.identifier?.rawValue == "haru-palette-results" }
      }
      guard let table = results(), let editor = window.firstResponder as? NSTextView else {
        fatalError("Command results or search focus missing")
      }
      precondition(table.visibleRect.height > 32 && table.numberOfRows > 3)
      let original = table.numberOfRows
      // Wrapping to the last result should scroll the list without moving
      // keyboard focus away from the field editor.
      func sendKey(_ code: UInt16, _ text: String) {
        NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
      }
      // Alternate both ends of the result set to exercise reuse and reveal.
      // Measure dispatch through display, excluding the focus check and wait.
      measure("paletteWrap", window: window, count: 12, settle: 0.10) { index in
        if index.isMultiple(of: 2) { sendKey(126, "\u{f700}") }
        else { sendKey(125, "\u{f701}") }
      } verify: { index in
        precondition(window.firstResponder === editor)
        if !index.isMultiple(of: 2) {
          precondition(table.visibleRect.minY < 2)
        } else if table.bounds.height > table.visibleRect.height + 48 {
          precondition(table.visibleRect.minY > 0)
        }
      }
      editor.insertText("zzzz-unmatched-haru-command", replacementRange: editor.selectedRange())
      pump(0.4)
      precondition((results()?.numberOfRows ?? 0) < original)
      editor.selectAll(nil)
      editor.insertText("", replacementRange: editor.selectedRange())
      pump(0.4)
      precondition(results()?.numberOfRows == original)
      sendKey(53, "\u{1b}")
      pump(0.25)
      precondition(w.paletteMode == nil && results() == nil)
      print("palette results passed")
    }
    func titlePoint(_ table: NSTableView, row: Int) -> CGPoint {
      let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as! AppKitTaskCell
      let title = cell.layoutSnapshot().titleFrame!
      return cell.convert(CGPoint(x: title.midX, y: title.midY), to: nil)
    }
    if phases.contains("cellActions") {
      let table = scrolls(window.contentView!).compactMap { $0.documentView as? NSTableView }.first!
      let rows = w.sections.first!.rows
      let pointer = table as! any HoverTarget
      func verifyNative(_ row: Int, editing: Bool) {
        let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false)!
        precondition(cell.identifier?.rawValue == "appkit-task")
        precondition(cell.subviews.allSatisfy { $0 is NSTextField })
        precondition(cell.subviews.count == (editing ? 1 : 0))
        if !editing {
          let actions = cell.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement } ?? []
          precondition(actions.count >= 3 && actions.first?.accessibilityRole() == .checkBox
            && actions.contains { $0.accessibilityRole() == .button })
        }
      }
      measure("hover", window: window, count: 16, settle: 0.03) { i in
        pointer.movePointer(to: titlePoint(table, row: i + 1))
      } verify: { i in
        precondition(w.editingRowID == nil)
        verifyNative(i + 1, editing: false)
      }
      pointer.clearHover()
      pump(0.2)
      measure("rename", window: window, count: 6, settle: 0.18) { i in
        click(window, titlePoint(table, row: i + 2))
      } verify: { i in
        precondition(w.editingRowID == rows[i + 1].id)
        verifyNative(i + 2, editing: true)
        let editor = window.firstResponder as! NSTextView
        editor.selectAll(nil)
        editor.insertText("Cancel me", replacementRange: editor.selectedRange())
        NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
        pump(0.18)
        precondition(w.editingRowID == nil && w.item(rows[i + 1].id)?.title == rows[i + 1].title)
      }
      print("cell action checks passed")
    }
    if phases.contains("cellParity") {
      let list = scrolls(window.contentView!).first { $0.documentView is NSTableView }!
      let table = list.documentView as! NSTableView
      let rows = w.sections.first!.rows
      func capture(_ name: String) {
        pump(0.45)
        let rect = table.rect(ofRow: 1).union(table.rect(ofRow: 8))
        let bitmap = table.bitmapImageRepForCachingDisplay(in: rect)!
        table.cacheDisplay(in: rect, to: bitmap)
        let url = URL(fileURLWithPath: env["HARU_TEST_DIR"]!).appendingPathComponent(name + ".png")
        try! bitmap.representation(using: .png, properties: [:])!.write(to: url)
      }
      capture("idle")
      let pointer = table as! any HoverTarget
      pointer.movePointer(to: titlePoint(table, row: 3))
      capture("hover")
      pointer.clearHover()
      clickCheckbox()
      capture("selecting")
      precondition(w.selection == [rows[0].id])
      clickCheckbox(row: 2)
      capture("extended")
      precondition(w.selection == [rows[0].id, rows[1].id], "Selection did not follow the second cell")
      w.endSelection()
      pump(0.4)
      // Start on an untouched, unhighlighted row without a prior hover.
      let point = titlePoint(table, row: 4)
      if env["HARU_DENSE"] != "1" {
        click(window, point)
        pump(0.4)
        precondition(w.editingRowID == rows[3].id, "Rename targeted the wrong cell")
        capture("editing")
        w.editingRowID = nil
      }
      print("cell parity interactions passed")
    }
    if phases.contains("denseProperties") {
      precondition(env["HARU_DENSE"] == "1" && !w.rightSidebarVisible)
      let list = scrolls(window.contentView!).first { $0.documentView is NSTableView }!
      let table = list.documentView as! NSTableView
      func inspect(_ stage: String) -> [UInt64] {
        var hashes = [UInt64]()
        pump(0.5)
        let visible = table.rows(in: table.visibleRect)
        for index in visible.location..<min(visible.location + 7, NSMaxRange(visible)) {
          guard let row = table.view(atColumn: 0, row: index, makeIfNecessary: false) else { continue }
          let rect = CGRect(x: row.bounds.midX, y: 0, width: floor(row.bounds.width / 2), height: row.bounds.height)
          let image = row.bitmapImageRepForCachingDisplay(in: rect)!
          row.cacheDisplay(in: rect, to: image)
          let bytes = image.bitmapData!
          var hash: UInt64 = 0
          for y in 0..<image.pixelsHigh {
            for x in 0..<(image.pixelsWide * image.bitsPerPixel / 8) {
              hash = hash &* 16777619 ^ UInt64(bytes[y * image.bytesPerRow + x])
            }
          }
          hashes.append(hash)
          print("properties", stage, index, image.pixelsWide, hash)
        }
        fflush(stdout)
        return hashes
      }
      // Find the intended command in the actual popover. Its window frame
      // includes OS-dependent chrome and may include an arrow on either edge.
      func mediumButton(_ root: NSView) -> NSButton? {
        if let button = root as? NSButton, button.title == "Medium" { return button }
        for child in root.subviews {
          if let match = mediumButton(child) { return match }
        }
        return nil
      }
      func priorityControl() -> NSButton? {
        for panel in NSApp.windows where panel !== window && panel.isVisible {
          if let content = panel.contentView, let control = mediumButton(content) { return control }
        }
        return nil
      }
      func priorityPoint(row: Int = 1) -> CGPoint {
        guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) else {
          fatalError("Priority row cell missing")
        }
        let children = cell.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement } ?? []
        guard let control = children.first(where: { $0.accessibilityLabel() == "Priority" }) else {
          fatalError("Priority control missing from row accessibility children")
        }
        let rect = control.accessibilityFrameInParentSpace()
        return cell.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
      }
      let initial = inspect("initial")
      precondition(Set(initial).count > 2)
      // Selection mode must disable the editors on every row, including
      // unselected siblings. It must also restore the original controls.
      clickCheckbox()
      let selected = inspect("selected")
      precondition(selected.count == initial.count && selected.count >= 3)
      precondition(w.selection == [w.displayedRows.first!.id])
      click(window, priorityPoint())
      pump(0.3)
      precondition(priorityControl() == nil, "Priority editor opened during selection")
      if w.selecting { clickCheckbox() }
      precondition(inspect("deselected") == initial && w.selection.isEmpty)

      func recycle(_ expected: [UInt64], prefix: String) {
        for delta: Int32 in [-1600, 1600] {
          let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
            wheel1: delta, wheel2: 0, wheel3: 0)!
          list.scrollWheel(with: NSEvent(cgEvent: event)!)
          let result = inspect(prefix + (delta < 0 ? "down" : "back"))
          if delta > 0 { precondition(expected == result, "Recycling changed property rendering") }
          precondition(delta < 0 ? list.documentVisibleRect.minY > 1500 : list.documentVisibleRect.minY < 1)
        }
      }
      clickCheckbox()
      pump(0.4)
      recycle(selected, prefix: "selection-")
      clickCheckbox()
      precondition(inspect("recycled") == initial && w.selection.isEmpty)
      recycle(initial, prefix: "")
      window.setContentSize(NSSize(width: 940, height: 730))
      precondition(inspect("narrow") != initial)
      window.setContentSize(NSSize(width: 1120, height: 730))
      precondition(inspect("restored") == initial, "Resizing lost a property")
      let id = w.sections.first!.rows.first!.id
      precondition(w.item(id)?.priority == 3)
      // Click the high-priority flag and choose Medium on the recycled row.
      click(window, priorityPoint())
      pump(0.6)
      guard let medium = priorityControl(), let panel = medium.window else {
        fatalError("Priority panel did not open")
      }
      print("priority popover width", panel.frame.width)
      click(panel, medium.convert(CGPoint(x: medium.bounds.midX, y: medium.bounds.midY), to: nil))
      pump(0.8)
      precondition(w.item(id)?.priority == 2, "Priority edit missed the recycled task")
      print("dense property checks passed")
    }
    if phases.contains("keyboardRows") {
      let list = scrolls(window.contentView!).first { $0.documentView is NSTableView }!
      let table = list.documentView as! NSTableView
      precondition(directRows(table) > 0)
      for modifiers: NSEvent.ModifierFlags in [[], .shift] {
        let key = modifiers.isEmpty ? "\t" : "\u{19}"
        for type in [NSEvent.EventType.keyDown, .keyUp] {
          NSApp.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: key, charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!)
        }
        pump(0.4)
        precondition(window.firstResponder != nil)
        precondition(directRows(table) > 0)
      }
    }
    if phases.contains("passiveHits") {
      // Hit two formerly passive rows without a preceding hover. Use the
      // table's coordinate space so sidebar state does not shift the target.
      let list = scrolls(window.contentView!).first { $0.documentView is NSTableView }!
      let table = list.documentView as! NSTableView
      let rows = w.sections.first!.rows
      func tap(_ row: Int, _ x: CGFloat) {
        click(window, table.convert(CGPoint(x: x, y: table.rect(ofRow: row).midY), to: nil))
        pump(0.45)
      }
      tap(2, 200)
      precondition(w.editingRowID == rows[1].id, "First click missed the passive title")
      w.editingRowID = nil
      pump(0.35)
      let task = rows[2]
      let depth = w.plan.depth[task.id.uuidString] ?? 0
      tap(3, TaskRowMetrics.completionCenterX(depth: depth))
      precondition(w.item(task.id)?.completed != nil, "First click missed the passive completion target")
      print("passive hits passed")
    }
    if phases.contains("rowHits") {
      let list = scrolls(window.contentView!).first { $0.documentView is NSTableView }!
      let table = list.documentView as! NSTableView
      let id = w.sections.first!.rows.first!.id
      let leading = TaskLeadingLayout(showsPriority: w.listProperties.contains(.priority))
      let firstTitlePoint = table.convert(
        CGPoint(x: leading.contentX(depth: 0) + 12, y: table.rect(ofRow: 1).midY), to: nil)
      click(window, firstTitlePoint)
      pump(0.4)
      precondition(w.editingRowID == id, "Title tap did not enter editing")
      if let editor = window.firstResponder as? NSTextView {
        precondition(editor.selectedRange().length == 0,
          "Inline rename click should place a caret rather than select all (range=\(editor.selectedRange()))")
      } else {
        preconditionFailure("Inline rename editor did not become first responder")
      }
      w.editingRowID = nil
      pump(0.4)

      // Clicking a visible row away from center must rename inline without
      // scrolling/jump-centering and should place a caret rather than select all.
      let targetScrollY = min(200, max(0, table.bounds.height - table.visibleRect.height))
      table.scroll(NSPoint(x: 0, y: targetScrollY))
      pump(0.35)
      let scrollBefore = table.visibleRect.minY
      let visibleRows = table.rows(in: table.visibleRect)
      let rowToRename = (visibleRows.location..<NSMaxRange(visibleRows)).first { idx in
        guard let cell = table.view(atColumn: 0, row: idx, makeIfNecessary: false) else { return false }
        let r = table.rect(ofRow: idx)
        return cell.identifier?.rawValue == "appkit-task"
          && r.minY >= table.visibleRect.minY + 120
          && r.midY < table.visibleRect.midY - 60
      }!
      let cell = table.view(atColumn: 0, row: rowToRename, makeIfNecessary: false) as! AppKitTaskCell
      let rowTaskID = cell.task!
      let titleName = w.item(rowTaskID)!.name
      let titleElement = (cell.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement } ?? [])
        .first { $0.accessibilityLabel() == titleName }!
      let titleRect = titleElement.accessibilityFrameInParentSpace()
      let titlePoint = cell.convert(CGPoint(x: titleRect.minX + min(18, titleRect.width / 2), y: titleRect.midY), to: nil)
      click(window, titlePoint)
      pump(0.4)
      precondition(w.editingRowID == rowTaskID, "Title click did not start inline rename")
      precondition(abs(table.visibleRect.minY - scrollBefore) < 0.5,
        "Inline rename scrolled the list from \(scrollBefore) to \(table.visibleRect.minY)")
      if let editor = window.firstResponder as? NSTextView {
        precondition(editor.selectedRange().length == 0,
          "Inline rename click should place a caret rather than select all (range=\(editor.selectedRange()))")
      } else {
        preconditionFailure("Inline rename editor did not become first responder")
      }
      w.editingRowID = nil
      pump(0.25)

      // Programmatic/keyboard inline rename on an already-visible row must
      // also keep the viewport stationary rather than jump-centering.
      let programmaticScrollBefore = table.visibleRect.minY
      w.editingRowID = rowTaskID
      pump(0.35)
      precondition(abs(table.visibleRect.minY - programmaticScrollBefore) < 0.5,
        "Programmatic inline rename scrolled an already-visible row from \(programmaticScrollBefore) to \(table.visibleRect.minY)")
      w.editingRowID = nil
      pump(0.2)

      // Scroll back and verify whitespace click opens the task.
      table.scroll(NSPoint(x: 0, y: 0))
      pump(0.35)
      let firstWhitespacePoint = table.convert(
        CGPoint(x: table.bounds.width - 40, y: table.rect(ofRow: 1).midY), to: nil)
      click(window, firstWhitespacePoint)
      pump(0.4)
      precondition(w.selected == id, "Row whitespace did not open task")
      print("row hits passed")
    }
    if phases.contains("complete") {
      let id = w.sections.first!.rows.first!.id
      precondition(w.item(id)?.completed == nil)
      memory("pre-complete")
      measure("complete", window: window, settle: 0.65) { _ in
        click(window, CGPoint(x: 285, y: 578))
      } verify: { _ in
        precondition(w.item(id)?.completed != nil, "Completion click failed")
        print("completed in place", w.sections.first?.rows.first?.id == id)
        precondition(w.feedback.displayedToasts.isEmpty, "Individual completion should stay silent")
      }
    }
    if phases.contains("menus") {
      // Wait for a newly visible panel. Window creation and dismissal can
      // outlast the normal settle interval on a busy machine.
      func panels() -> [NSWindow] {
        NSApp.windows.filter { $0 !== window && $0.isVisible && $0.frame.width >= 150 }
      }
      func waitForPanel(_ trigger: () -> Void) -> NSWindow {
        let existing = Set(panels().map(ObjectIdentifier.init))
        trigger()
        let deadline = Date(timeIntervalSinceNow: 2)
        repeat {
          pump(0.025)
          if let panel = panels().first(where: { !existing.contains(ObjectIdentifier($0)) }) {
            pump(0.2)
            // AppKit may replace a transient window during presentation.
            // Only accept a newly visible panel that survives settling.
            if panel.isVisible { return panel }
          }
        } while Date() < deadline
        fatalError("Expected a new popover")
      }
      // Opening twice catches stale presentation bindings after dismissal.
      for _ in 0..<2 {
        let popover = waitForPanel { click(window, CGPoint(x: 1005, y: 578)) }
        precondition(popover.frame.width >= 200)
        click(popover, CGPoint(x: 100, y: popover.frame.height - 40))
        let deadline = Date(timeIntervalSinceNow: 2)
        repeat { pump(0.025) } while popover.isVisible && Date() < deadline
        precondition(!popover.isVisible, "Status popover did not dismiss")
        pump(0.15)
      }
      let point = CGPoint(x: 440, y: 578)
      let contextMenu = waitForPanel {
        for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
          NSApp.postEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
        }
      }
      // Choose Add connection on the first task. A direct cancelOperation
      // on the popover window bypasses the menu's own dismissal handler.
      let target = w.sections.first!.rows.first!.id
      contextMenu.contentView?.layoutSubtreeIfNeeded()
      contextMenu.displayIfNeeded()
      pump(0.25)
      click(contextMenu, CGPoint(x: contextMenu.frame.width / 2, y: contextMenu.frame.height - 31))
      let deadline = Date(timeIntervalSinceNow: 2)
      repeat { pump(0.025) } while (contextMenu.isVisible || w.connection == nil) && Date() < deadline
      print("context menu dismissed", !contextMenu.isVisible, "target matched", w.connection?.rows.first?.id == target)
      fflush(stdout)
      precondition(!contextMenu.isVisible, "Context menu did not dismiss")
      precondition(w.connection?.tool == .related && w.connection?.rows.first?.id == target,
        "Context menu action missed the first task")
      w.connection = nil
      pump(0.35)
      // Hosted sidebars and library rows share a different secondary-click
      // bridge. Exercise it separately from the task cell's own action menu.
      let fixture = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 250, height: 80),
        styleMask: [.titled], backing: .buffered, defer: false)
      fixture.isReleasedWhenClosed = false
      var taps = 0
      var actions = 0
      fixture.contentView = NSHostingView(rootView: Button {
        taps += 1
      } label: {
        Text("Row").frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
      }.buttonStyle(.plain).haruContextMenu {
        Button("Row action") { actions += 1 }
      })
      fixture.makeKeyAndOrderFront(nil)
      pump(0.3)
      let center = CGPoint(x: 125, y: 40)
      click(fixture, center)
      pump(0.15)
      precondition(taps == 1)
      for control in [false, true] {
        let menu = waitForPanel {
          let types: [NSEvent.EventType] = control ? [.leftMouseDown, .leftMouseUp] : [.rightMouseDown, .rightMouseUp]
          for type in types {
            NSApp.postEvent(NSEvent.mouseEvent(with: type, location: center,
              modifierFlags: control ? .control : [], timestamp: ProcessInfo.processInfo.systemUptime,
              windowNumber: fixture.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
              pressure: 1)!, atStart: false)
          }
        }
        click(menu, CGPoint(x: menu.frame.width / 2, y: menu.frame.height / 2))
        pump(0.35)
        precondition(!menu.isVisible && taps == 1 && actions == (control ? 2 : 1))
      }
      fixture.orderOut(nil)
      fixture.contentView = nil
      fixture.close()
      print("menus passed")
    }
    if phases.contains("extendSelection") {
      let rows = w.sections.first!.rows
      precondition(rows.count >= 2)
      let first = rows[0].id, second = rows[1].id
      for row in rows.prefix(2) {
        let targets = Set(row.links.filter { $0.target.domain == .tasks }.map(\.target.id))
        let expected = w.items.filter { other in
          !other.trashed && other.id != row.id &&
            (targets.contains(other.id) || other.links.contains { $0.target == row.ref } ||
              row.body.contains(other.referenceText) || other.body.contains(row.referenceText) ||
              other.duplicateOf == row.id.uuidString)
        }.map(\.id)
        precondition(w.inspectorConnections(for: row).map(\.id) == expected)
        precondition(w.inspectorConnections(for: row).map(\.id) == expected)
      }
      clickCheckbox()
      pump(0.4)
      precondition(w.selection == [first])
      // Separate entry and exit costs from changes within selection mode.
      measure("extendSelection", window: window, count: 8) { _ in
        clickCheckbox(row: 2)
      } verify: { i in
        precondition(w.selection == (i.isMultiple(of: 2) ? [first, second] : [first]))
        precondition(w.contextualSelection == (i.isMultiple(of: 2) ? .tasks([first, second]) : .task(first)))
      }
      clickCheckbox()
      pump(0.4)
      precondition(w.selection.isEmpty && !w.selecting)
    }
    if phases.contains("select") {
      let id = w.sections.first!.rows.first!.id
      measure("select", window: window, count: 8) { _ in
        clickCheckbox()
      } verify: { i in
        if w.selection != (i.isMultiple(of: 2) ? [id] : []) {
          fatalError("Checkbox click \(i) expected \(id), got \(w.selection), offset \(w.listOffset)")
        }
      }
    }
    if phases.contains("fold") {
      let paired = env["HARU_TWO_GROUPS"] == "1"
      func height() -> CGFloat {
        scrolls(window.contentView!).compactMap { $0.documentView?.frame.height }.max() ?? 0
      }
      let full = height()
      if paired { precondition(w.sections.count == 2 && full > 4000) }
      measure("fold", window: window, count: 8) { _ in
        click(window, CGPoint(x: 255, y: 614))
      } verify: { i in
        let expanded = !i.isMultiple(of: 2)
        precondition(w.foldedSections.isEmpty == expanded, "Header event failed")
        let rendered = height()
        if paired {
          // The other group must stay visible and reachable by keyboard.
          let expected = expanded ? UXWorkload.count : w.sections[1].rows.count
          precondition(w.displayedRows.count == expected)
          let ratio = rendered / full
          precondition(expanded ? ratio > 0.8 : (0.3...0.7).contains(ratio))
        } else {
          precondition((rendered > 1800) == expanded, "Folded state and rendered list disagree")
        }
      }
    }
    func picker() -> NSWindow? {
      NSApp.windows.first {
        $0.isVisible && $0 !== window && abs($0.frame.width - 270) < 5
      }
    }
    func waitForPicker() {
      let deadline = Date(timeIntervalSinceNow: 2)
      while picker() == nil && Date() < deadline { pump(0.02) }
    }
    if phases.contains("layoutPicker") {
      func show() -> NSWindow {
        click(window, CGPoint(x: 894, y: 708))
        waitForPicker()
        pump(0.15)
        guard let panel = picker() else { fatalError("Layout picker did not open") }
        print("picker size", panel.frame.size)
        fflush(stdout)
        return panel
      }
      let first = show()
      let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: first.windowNumber, context: nil,
        characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53)!
      first.sendEvent(escape)
      pump(0.3)
      precondition(!first.isVisible, "Layout picker did not cancel")
      let second = show()
      click(window, CGPoint(x: 630, y: 708))
      pump(0.3)
      precondition(!second.isVisible, "Layout picker survived outside click")
      let third = show()
      window.setContentSize(NSSize(width: 990, height: 730))
      pump(0.3)
      if third.isVisible { third.cancelOperation(nil) }
      pump(0.3)
      precondition(!third.isVisible && w.layout == .list)
      print("picker dismissal passed")
    }
    if phases.contains("selectedFrames") {
      clickCheckbox()
      pump(0.4)
      precondition(w.selection == [w.displayedRows.first!.id])
      scroll("selected", window: window)
    }
    if phases.contains("scroll") { scroll("scroll", window: window) }
    for target in [TaskLayout.timeline, .board, .matrix, .calendar] where phases.contains(target.rawValue.lowercased()) {
      for layout in [target, .list] {
        measure("picker", window: window) { _ in
          click(window, CGPoint(x: 894, y: 708))
        } verify: { _ in
          waitForPicker()
        }
        guard let popover = picker() else { fatalError("No layout popover from \(w.layout)") }
        let y: CGFloat
        switch layout {
        case .matrix: y = 146
        case .timeline: y = 176
        case .calendar: y = 206
        case .board: y = 236
        default: y = 266
        }
        let point = CGPoint(x: 105, y: y)
        measure(layout.rawValue, window: window) { _ in
          click(popover, point)
        } verify: { _ in
          precondition(w.layout == layout, "Layout event failed")
        }
        if layout == .timeline {
          if env["HARU_IDLE"] == "1" { pump(3); memory("timeline-idle") }
          if env["HARU_DATED"] == "1" {
            precondition(w.scheduleRows.filter { $0.scheduledStart != nil }.count == UXWorkload.count)
            if env["HARU_AXIS"] == "horizontal" { scroll("timeline-x", window: window, horizontal: true) }
            else { scroll("timeline-y", window: window) }
          } else {
            scroll("timeline-x", window: window, horizontal: true)
          }
        } else if layout == .matrix || layout == .calendar {
          scroll(layout == .matrix ? "matrix-y" : "calendar-y", window: window)
        } else if layout == .board {
          if env["HARU_FRAMES"] == "1" && env["HARU_AXIS"] == "horizontal" {
            scroll("board-x", window: window, horizontal: true)
          } else {
            scroll("board-y", window: window)
          }
        }
      }
    }
  }

  static func exercise() {
    let w = TaskList()
    library = w
    precondition(w.ready && w.items.count == UXWorkload.count)
    w.browse(.all)
    w.layout = .list
    w.setGrouping("Priority")
    if env["HARU_DENSE"] == "1" {
      w.listProperties = Set(TaskPropertyKey.allCases)
      w.expandedLists = Set(w.catalog.groups(.project).map(\.id))
      let children = w.items.filter { $0.parentID != nil }.count
      print("dense", w.items.count, "tasks", children, "children", w.plan.blocked.count, "blocked",
        w.listProperties.count, "properties", w.items.filter { $0.taskReference != nil }.count, "references")
      fflush(stdout)
      precondition(children > 0 && w.items.allSatisfy { $0.milestoneID != nil && $0.tagIDs?.count == 3 })
    }
    w.selected = nil
    w.highlighted = w.sections.first?.rows.first?.id
    // The drag source requires a key window. Keep the replay local without
    // activating the benchmark application over the user's desktop.
    final class SidebarWindow: NSWindow {
      override var isKeyWindow: Bool { true }
    }
    let windowType = env["HARU_PHASES"] == "sidebar" ? SidebarWindow.self : NSWindow.self
    let window = windowType.init(contentRect: NSRect(x: 50, y: 60, width: 1120, height: 730),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    mountedWindow = window
    window.isReleasedWhenClosed = false
    window.isExcludedFromWindowsMenu = true
    window.tabbingMode = .disallowed
    window.animationBehavior = .none
    measure("mount", window: window) { _ in
      window.contentView = taskDesktop(w)
      host = window.contentView
      window.makeKeyAndOrderFront(nil)
      if env["HARU_FRAMES"] == "1" { window.orderFrontRegardless() }
    } verify: { _ in precondition(window.isVisible) }
    if env["HARU_HOVER"] == "1" {
      // Place the fixture under the pointer without moving the user's cursor.
      let point = NSEvent.mouseLocation
      window.setFrameOrigin(CGPoint(x: point.x - 605, y: point.y - 375))
    }
    pump(0.25)
    if env["HARU_INSPECTOR"] == "1" { precondition(w.rightSidebarVisible) }
    interactions(w, window)
    precondition(w.error == nil, w.error ?? "")
    window.orderOut(nil)
    window.contentView = nil
    window.close()
  }
}

@MainActor private final class RowDrop: NSObject, NSDraggingInfo {
  let draggingDestinationWindow: NSWindow?
  let draggingLocation: CGPoint
  let draggingPasteboard = NSPasteboard.withUniqueName()
  let draggingSourceOperationMask: NSDragOperation = .move
  var draggingSource: Any? { self }
  let draggingSequenceNumber = 42
  var draggingFormation: NSDraggingFormation = .none
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1
  var springLoadingHighlight: NSSpringLoadingHighlight { .none }
  var draggedImageLocation: CGPoint { draggingLocation }
  nonisolated var draggedImage: NSImage? { nil }
  func slideDraggedImage(to point: NSPoint) {}
  func resetSpringLoading() {}
  func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?,
    classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
    var stop: ObjCBool = false
    block(NSDraggingItem(pasteboardWriter: draggingPasteboard.pasteboardItems!.first!), 0,
          &stop)
  }
  init(view: NSView, payload: String, point: CGPoint = CGPoint(x: 130, y: 29)) {
    draggingDestinationWindow = view.window
    draggingLocation = view.convert(point, to: nil)
    super.init()
    draggingPasteboard.setString(payload, forType: .string)
  }
}
