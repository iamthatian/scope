#if GRAPH_PROFILE
  import AppKit
  import QuartzCore

  // Compiled only by profile-task-graph.sh, alongside the normal Application entry point.
  @MainActor final class GraphAppProfile: NSObject {
    static let shared = GraphAppProfile()
    weak var surface: GraphPointer.Surface?
    private var link: CADisplayLink?
    var running: Bool { started && (0..<6).contains(step) }
    private let seconds = min(
      60, max(1, Int(ProcessInfo.processInfo.environment["GRAPH_SECONDS"] ?? "") ?? 2))
    private var step = ProcessInfo.processInfo.environment["GRAPH_120_ONLY"] == "1" ? 2 : -1
    private var started = false
    private var resized = false
    private var occluded = false
    private var frame = 0
    private var startPoint = CGPoint.zero
    private var last = CGPoint.zero
    private var scale: CGFloat = 1
    private var samples: [String] = []
    private var sample = ""
    private let count = Int(ProcessInfo.processInfo.environment["GRAPH_COUNT"] ?? "") ?? 25
    private var hz: Int { step < 3 ? 60 : 120 }
    private let actions = ["drag", "pan", "zoom"]
    private var path = ""

    func start(_ model: TaskList) {
      guard let dir = ProcessInfo.processInfo.environment["HARU_TEST_DIR"],
        dir.hasPrefix("/tmp/haru-graph."), Kind.isTest, model.items.isEmpty
      else { exit(2) }
      DispatchQueue.main.asyncAfter(deadline: .now() + Double(55 + seconds * 8)) { exit(7) }
      path = dir + "/frames.csv"
      var rows: [Todo] = []
      for i in 0..<count {
        let previous = i % 5 == 0 ? [] : [rows[i - (i % 5 == 3 ? 2 : 1)].id.uuidString]
        rows.append(Todo(title: "Review milestone \(i + 1)", dependencies: previous, revision: 1))
      }
      do { try TaskAccess.create(rows) } catch {
        print(error)
        exit(3)
      }
      model.reload()
      model.browse(.all)
      model.showGraph(nil)
      NSApp.activate(ignoringOtherApps: true)
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.prepare() }
    }

    private func prepare() {
      guard let surface, let window = surface.window, let screen = window.screen,
        let scene = surface.scene, scene.layout.keys.count == count
      else {
        print("Missing graph", surface?.scene?.layout.keys.count as Any)
        exit(4)
      }
      if !resized && ProcessInfo.processInfo.environment["GRAPH_MAXIMIZE"] == "1" {
        resized = true
        window.setFrame(screen.visibleFrame, display: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.prepare() }
        return
      }
      // Keep the isolated test window visible during the short capture.
      window.level = .floating
      window.makeKeyAndOrderFront(nil)
      print(
        "Display", screen.localizedName, screen.maximumFramesPerSecond, "Hz, canvas",
        surface.bounds, "nodes", count)
      if !surface.accelerated {
        let driver = surface.displayLink(target: self, selector: #selector(baselineTick(_:)))
        link = driver
        driver.add(to: .main, forMode: .common)
      }
      started = true
      advance()
    }

    private func advance() {
      sample = ""
      step += 1
      frame = -35
      guard step < 6 else {
        link?.invalidate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
          try! (["rate,phase,frame,kind,time,ms"] + self.samples).joined(separator: "\n")
            .write(toFile: self.path, atomically: true, encoding: .utf8)
          if self.occluded {
            print("Profile window was occluded")
            exit(8)
          }
          exit(0)
        }
        return
      }
      let rate = Float(hz)
      let range = CAFrameRateRange(
        minimum: rate, maximum: rate, preferred: rate)
      link?.preferredFrameRateRange = range
      surface?.profileRate(range)
      let scene = surface!.scene!
      scene.fit()
      let key = scene.layout.keys[1]
      let rect = scene.layout.boxes[key]!
      let camera = scene.camera
      startPoint = CGPoint(
        x: rect.midX * camera.scale + camera.offset.x, y: rect.midY * camera.scale + camera.offset.y
      )
      if step % 3 == 1 { startPoint = CGPoint(x: 8, y: 8) }
      scale = camera.scale
      last = startPoint
    }
    private func event(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
      let v = surface!
      return NSEvent.mouseEvent(
        with: type, location: v.convert(p, to: nil), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: v.window!.windowNumber,
        context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    @objc private func baselineTick(_ sender: CADisplayLink) { tick() }
    func tick() {
      guard step < 6, let v = surface, let scene = v.scene else { return }
      if v.window?.occlusionState.contains(.visible) != true { occluded = true }
      frame += 1
      let mode = step % 3
      if frame == -20 && mode != 2 {
        v.mouseDown(with: event(.leftMouseDown, startPoint))
        if mode == 0 { precondition(!scene.selection.isEmpty) }
      }
      if frame < -18 { return }
      if frame >= seconds * hz {
        sample = ""
        if mode != 2 { v.mouseUp(with: event(.leftMouseUp, last)) }
        advance()
        return
      }
      if frame >= 0 { sample = "\(hz),\(actions[mode]),\(frame)" }
      let t = Double(frame) / Double(hz) * .pi
      let now = CACurrentMediaTime()
      if mode == 2 {
        let target = scale * (1.08 + 0.36 * sin(t))
        v.magnify(by: target / scene.camera.scale - 1, at: scene.midpoint)
      } else {
        last = CGPoint(x: startPoint.x + 90 * sin(t), y: startPoint.y + 55 * sin(2 * t))
        v.mouseDragged(with: event(.leftMouseDragged, last))
      }
      if !sample.isEmpty {
        samples.append("\(sample),input,\(now),\((CACurrentMediaTime()-now)*1000)")
      }
    }
    func drawn(_ started: CFTimeInterval) {
      if !sample.isEmpty {
        samples.append("\(sample),draw,\(started),\((CACurrentMediaTime()-started)*1000)")
      }
    }
    func track(_ update: CAMetalDisplayLink.Update, command: MTLCommandBuffer) {
      let key = sample
      guard !key.isEmpty else { return }
      let deadline = update.targetTimestamp
      let target = update.targetPresentationTimestamp
      samples.append("\(key),deadline,\(deadline),0")
      samples.append("\(key),target,\(target),0")
      command.addCompletedHandler { buffer in
        let start = buffer.gpuStartTime
        let end = buffer.gpuEndTime
        DispatchQueue.main.async {
          self.samples.append("\(key),gpu,\(end),\((end-start)*1000)")
        }
      }
      update.drawable.addPresentedHandler { presented in
        let stamp = presented.presentedTime
        DispatchQueue.main.async { self.samples.append("\(key),present,\(stamp),0") }
      }
    }
  }
#endif
