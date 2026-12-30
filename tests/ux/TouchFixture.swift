// Isolated Simulator app linked to the same SwiftUI surfaces as Haru.
import UIKit
import Combine
import SwiftUI
@testable import TouchUI

@MainActor final class FixtureWindow: UIWindow {
  // Unified log machTimestamp is continuous time. CADisplayLink and UITouch
  // use uptime. Measure their offset at each end to reject sleep or clock jumps.
  private var timebase = mach_timebase_info_data_t()
  private var initialOffset = 0.0
  private func offset() -> Double {
    let before = CACurrentMediaTime()
    let ticks = mach_continuous_time()
    let after = CACurrentMediaTime()
    return Double(ticks) * secondsPerTick - (before + after) / 2
  }
  private var secondsPerTick: Double {
    Double(timebase.numer) / Double(timebase.denom) / 1e9
  }

  var started: Double?
  var sessionEnd: Double?
  var observer: AnyCancellable?
  var cancelled = false
  var ended: Double?
  var samples = [(Double, UInt64)]()
  var verify: () -> Bool = { false }
  var region = CGRect.zero
  var route = ""
  var link: CADisplayLink?
  var result: URL { URL.documentsDirectory.appending(path: route + ".txt") }

  private var lines = [String]()
  func log(_ message: String) { lines.append(message) }

  private func flush() {
    let previous = (try? String(contentsOf: result, encoding: .utf8)) ?? ""
    try! (previous + lines.joined(separator: "\n") + "\n").write(to: result, atomically: true, encoding: .utf8)
  }

  override func sendEvent(_ event: UIEvent) {
    if let touch = event.allTouches?.first {
      switch touch.phase {
      case .began:
        started = touch.timestamp
        log("began \(touch.location(in: self)) \(touch.timestamp)")
      case .ended, .cancelled:
        if ended != nil { break }
        cancelled = touch.phase == .cancelled
        ended = touch.timestamp
        log("\(touch.phase == .ended ? "ended" : "cancelled") \(touch.location(in: self)) \(touch.timestamp)")
        DispatchQueue.main.asyncAfter(deadline: .now() + (cancelled ? 1.8 : 0.65)) { self.report() }
      default: break
      }
    }
    super.sendEvent(event)
  }

  func measure() {
    observer = DragSessionCoordinator.shared.$activeTaskIDs.dropFirst().sink { [weak self] ids in
      if ids.isEmpty { self?.sessionEnd = CACurrentMediaTime() }
    }
    mach_timebase_info(&timebase)
    initialOffset = offset()
    log("run \(Date())")
    log("screen \(bounds) hz \(screen.maximumFramesPerSecond) region \(region)")
    let display = CADisplayLink(target: self, selector: #selector(tick(_:)))
    display.preferredFramesPerSecond = screen.maximumFramesPerSecond
    display.add(to: .main, forMode: .common)
    link = display
  }

  @objc func tick(_ display: CADisplayLink) {
    guard started != nil || samples.isEmpty || display.timestamp - samples.last!.0 > 0.15 else { return }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let renderer = UIGraphicsImageRenderer(size: region.size, format: format)
    let image = renderer.image { context in
      context.cgContext.translateBy(x: -region.minX, y: -region.minY)
      drawHierarchy(in: bounds, afterScreenUpdates: false)
    }
    guard let bytes = image.cgImage?.dataProvider?.data, let base = CFDataGetBytePtr(bytes) else { return }
    var hash: UInt64 = 0
    for i in stride(from: 0, to: CFDataGetLength(bytes), by: 4) { hash = hash &* 16777619 ^ UInt64(base[i]) }
    samples.append((display.timestamp, hash))
  }

  func report() {
    link?.invalidate()
    defer { flush() }
    guard let start = started, let end = ended,
      let before = samples.last(where: { $0.0 < start }), let last = samples.last,
      let change = samples.lastIndex(where: { $0.1 != last.1 }),
      verify(), before.1 != last.1, !cancelled || sessionEnd != nil,
      abs(offset() - initialOffset) < 0.0005
    else { log("FAIL invalid gesture, frames, clock or commit"); return }
    let record: [String: Any] = [
      "route": route, "pid": ProcessInfo.processInfo.processIdentifier,
      "hz": screen.maximumFramesPerSecond, "start": start,
      "touchEnd": cancelled ? NSNull() : end as Any,
      "sessionEnd": sessionEnd as Any? ?? NSNull(),
      "stable": samples[change + 1].0, "last": last.0,
      "secondsPerTick": secondsPerTick, "offset": initialOffset,
      "frames": samples.count,
    ]
    log(String(decoding: try! JSONSerialization.data(withJSONObject: record), as: UTF8.self))
  }
}

@main @MainActor final class FixtureApp: UIResponder, UIApplicationDelegate {
  func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
    options: UIScene.ConnectionOptions) -> UISceneConfiguration {
    let config = UISceneConfiguration(name: nil, sessionRole: session.role)
    config.delegateClass = FixtureScene.self
    return config
  }
}

@MainActor final class FixtureScene: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
    guard let scene = scene as? UIWindowScene else { return }
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    setenv("HARU_TEST_DIR", root.path, 1)
    let win = FixtureWindow(windowScene: scene)
    window = win
    #if NOTES
    win.route = "canvas"
    let w = Notebook()
    let note = Note(board: ["c0": BoardCard(text: "Example", x: 50, y: 125)], title: "Touch", revision: 1)
    try! Storage.write(note)
    w.reload()
    win.rootViewController = UIHostingController(rootView: NoteBoard(w: w, id: note.id, embedded: true))
    win.verify = { (w.item(note.id)?.board?["c0"]?.x ?? 0) > 90 && (w.item(note.id)?.revision ?? 0) > 1 }
    win.region = CGRect(x: 244, y: 270, width: 117, height: 94)
    #else
    let route = CommandLine.arguments.first { ["matrix","timeline","board"].contains($0) } ?? "timeline"
    win.route = route
    let task = Todo(title: "Sample", taskDate: TaskDate(.now, end: Date().addingTimeInterval(3600), timed: true), estimate: 60, revision: 1)
    let other = Todo(title: "Second", taskDate: task.taskDate, estimate: 60, revision: 1)
    try! TaskAccess.create(route == "board" ? [task, other] : [task])
    let w = TaskList()
    w.browse(.all)
    w.selected = nil
    w.layout = TaskLayout.allCases.first { $0.rawValue.lowercased() == route }!
    switch route {
    case "matrix":
      win.rootViewController = UIHostingController(rootView: PriorityMatrix(w: w, open: { _ in }))
      win.region = CGRect(x: 24, y: 118, width: 142, height: 65)
      win.verify = { w.plan.matrix[0].contains(task.id) }
    case "board":
      win.rootViewController = UIHostingController(rootView: TaskBoard(w: w, open: { _ in }))
      win.region = CGRect(x: 44, y: 163, width: 140, height: 30)
      let first = try! w.boardProjection().cards.values.first { $0.count == 2 }!.first!.id
      win.verify = {
        guard let rows = try? w.boardProjection().cards.values.first(where: { $0.count == 2 }) else { return false }
        return rows.first?.id != first && rows.last?.id == first
      }
    default:
      win.rootViewController = UIHostingController(rootView: TaskSchedule(w: w, open: { _ in }))
      win.region = CGRect(x: 286, y: 164, width: 109, height: 68)
      win.verify = { w.item(task.id).map { $0.scheduledStart != task.scheduledStart && $0.revision > 1 } ?? false }
    }
    #endif
    win.makeKeyAndVisible()
    win.measure()
  }
}
