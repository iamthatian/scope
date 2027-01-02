import AppKit

@MainActor func workspaceDescendants(_ view: NSView) -> [NSView] {
  [view] + view.subviews.flatMap(workspaceDescendants)
}

@MainActor func workspaceSurfaceKind(_ view: NSView) -> String {
  if view is TaskDetailView { return "detail" }
  if view is HabitDetail { return "habitDetail" }
  if view is GraphSheet { return "graph" }
  if String(describing: type(of: view)).hasPrefix("HaruTrashView") { return "trash" }
  if view is HabitTracker { return "habits" }
  if view is HabitHistory { return "habitHistory" }
  if view is SessionHistory { return "sessionHistory" }
  if view is CalendarPanel { return "calendar" }
  if view is ProjectPortfolio { return "projects" }
  if view is ProjectOverviewCanvas { return "overview" }
  return "other"
}

@MainActor func workspaceExpectedKind(_ w: TaskList) -> String {
  if w.showsTaskDetail { return "detail" }
  if w.selectedHabit != nil { return "habitDetail" }
  if w.graphFocus != nil { return "graph" }
  if w.scope == .trash && w.group.isEmpty { return "trash" }
  if w.scope == .habits { return "habits" }
  if w.scope == .habitHistory { return "habitHistory" }
  if w.scope == .sessionHistory { return "sessionHistory" }
  if !w.isHistory && w.scope != .trash {
    switch w.paneLayout {
    case .calendar: return "calendar"
    case .projects: return "projects"
    case .overview: return w.currentProject != nil ? "overview" : "none"
    case .timeline, .graph:
      if w.paneLayout.reviewMode != nil { return "review" }
    default: break
    }
  }
  let layout: TaskLayout = w.isHistory || w.scope == .trash ? .list : w.layout
  let native = w.ready && !w.isHabitScope && w.scope != .sessionHistory
    && (w.scope != .trash || !w.group.isEmpty)
    && [.list, .board, .matrix].contains(layout)
    && w.graphFocus == nil && (w.selected == nil || w.selecting)
    && w.selectedHabit == nil && !Privacy.shared.locked
  return native ? "native:" + layout.rawValue : "none"
}

@MainActor final class WorkspaceTransitionProbe {
  let desktop: TaskWindowContent
  let model: TaskList
  var mixedDestinationFrames = 0
  var simultaneousRenderers = 0
  var competingHeaders = 0
  var staleDestinationSamples = 0
  var missingContentSamples = 0
  var issues: [String] = []
  var context = ""

  init(_ desktop: TaskWindowContent, _ model: TaskList) {
    self.desktop = desktop
    self.model = model
  }

  var panes: [TaskPane] {
    workspaceDescendants(desktop).compactMap { $0 as? TaskPane }
  }

  var primaryPane: TaskPane? {
    panes.first { $0.w === model }
  }

  func resetIssues() {
    issues.removeAll()
  }

  func reset() {
    mixedDestinationFrames = 0
    simultaneousRenderers = 0
    competingHeaders = 0
    staleDestinationSamples = 0
    missingContentSamples = 0
    issues.removeAll()
  }

  private func record(_ message: String) {
    if issues.count < 12 { issues.append(message) }
  }

  @discardableResult
  func sample(checkDestination: Bool) -> Bool {
    var ok = true
    let allToolbars = workspaceDescendants(desktop).compactMap { $0 as? TaskToolbar }
    for pane in panes where pane.window === desktop.window && pane.window != nil {
      let paneRect = pane.convert(pane.bounds, to: desktop)
      guard !paneRect.isEmpty else { continue }
      let native = pane.rendererHost.subviews.filter {
        !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
      }
      let surface = pane.currentSurface.flatMap {
        !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty ? $0 : nil
      }
      let headers = workspaceDescendants(pane).compactMap { $0 as? TaskPaneHeader }.filter {
        !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
      }
      let toolbars = allToolbars.filter { toolbar in
        guard !toolbar.isHiddenOrHasHiddenAncestor, !toolbar.visibleRect.isEmpty else { return false }
        let rect = toolbar.convert(toolbar.bounds, to: desktop)
        return abs(rect.minX - paneRect.minX) < 2 && abs(rect.minY - paneRect.minY) < 2
      }
      if native.count > 1 {
        simultaneousRenderers += 1
        mixedDestinationFrames += 1
        ok = false
        record("multiple visible native renderers in one pane: \(native.map { String(describing: type(of: $0)) })")
      }
      if native.count + (surface == nil ? 0 : 1) > 1 {
        mixedDestinationFrames += 1
        ok = false
        record("native renderer overlapped pane surface")
      }
      if toolbars.count > 1 {
        competingHeaders += 1
        ok = false
        record("multiple visible toolbars for one pane")
      }
      if toolbars.count + headers.count > 1 {
        competingHeaders += 1
        ok = false
        record("competing pane toolbar and pane header")
      }
      guard checkDestination else { continue }
      let expected = workspaceExpectedKind(pane.w)
      var matches = false
      if expected.hasPrefix("native:") {
        let layout = String(expected.dropFirst("native:".count))
        let typeOK: Bool
        switch layout {
        case TaskLayout.list.rawValue: typeOK = native.first is TaskListTable
        case TaskLayout.board.rawValue: typeOK = native.first is BoardRoot
        case TaskLayout.matrix.rawValue: typeOK = native.first is PriorityMatrix
        default: typeOK = false
        }
        matches = typeOK && surface == nil && toolbars.count == 1 && headers.isEmpty
      } else if expected == "calendar" {
        // Calendar keeps the collection toolbar and view strip above its surface.
        matches = surface.map(workspaceSurfaceKind) == "calendar" && native.isEmpty
          && toolbars.count == 1 && headers.isEmpty
      } else if expected == "review" {
        matches = surface != nil && native.isEmpty && toolbars.isEmpty && headers.count == 1
      } else if expected != "none" {
        matches = surface != nil && workspaceSurfaceKind(surface!) == expected
          && native.isEmpty && toolbars.isEmpty && headers.count == 1
      } else {
        matches = native.isEmpty && surface == nil && toolbars.isEmpty
      }
      if !matches {
        staleDestinationSamples += 1
        if staleDestinationSamples <= 3 {
          let raw = pane.currentSurface
          let hidden = raw?.isHiddenOrHasHiddenAncestor ?? false
          let rect = raw?.frame ?? .zero
          let visible = raw?.visibleRect ?? .zero
          let rawKind = raw.map(workspaceSurfaceKind) ?? "nil"
          record("[\(context)] pane=\(ObjectIdentifier(pane)) panes=\(panes.count) expected=\(expected) native=\(native.count) surface=\(surface.map { workspaceSurfaceKind($0) } ?? "nil") rawSurface=\(rawKind) hidden=\(hidden) frame=\(rect) visible=\(visible) toolbars=\(toolbars.count) headers=\(headers.count) rect=\(paneRect)")
        }
        if native.isEmpty && surface == nil && expected != "none" { missingContentSamples += 1 }
        ok = false
      }
    }
    return ok
  }

  func matchesCurrentDestination() -> Bool {
    let stale = staleDestinationSamples
    let missing = missingContentSamples
    let savedIssues = issues
    _ = sample(checkDestination: true)
    let matched = staleDestinationSamples == stale
    staleDestinationSamples = stale
    missingContentSamples = missing
    issues = savedIssues
    return matched
  }
}

@main @MainActor struct WorkspaceTransitionBench {
  static func main() {
    precondition(ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-transition.") == true)
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()

    let model = TaskList()
    let desktop = taskDesktop(model)
    final class Window: TaskWindow {
      override var isKeyWindow: Bool { true }
    }
    let window = Window(contentRect: CGRect(x: 0, y: 0, width: 1440, height: 800),
      styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isReleasedWhenClosed = false
    window.contentView = desktop
    window.alphaValue = 0.01
    window.orderBack(nil)
    defer {
      window.orderOut(nil)
      window.contentView = nil
      window.close()
    }

    func drainMainQueue() {
      var done = false
      DispatchQueue.main.async { done = true }
      let deadline = Date(timeIntervalSinceNow: 5)
      while !done && Date() < deadline {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))
      }
      precondition(done, "Main queue did not drain")
    }
    func settle(_ seconds: TimeInterval = 0.12) {
      drainMainQueue()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
      desktop.layoutSubtreeIfNeeded()
    }
    func until(_ label: String, _ ready: () -> Bool) {
      let deadline = Date(timeIntervalSinceNow: 4)
      while !ready() && Date() < deadline {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        desktop.layoutSubtreeIfNeeded()
      }
      precondition(ready(), "Timed out waiting for \(label)")
    }

    until("workspace ready") { model.ready && desktop.bounds.width > 0 }
    until("pane mounted") { workspaceDescendants(desktop).contains { $0 is TaskPane } }

    let today = Calendar.current.startOfDay(for: Date())
    let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today)!
    let seeded = (0..<48).map { Todo(title: "Transition Gate Task \($0)", revision: 1) }
    try! TaskAccess.create(seeded)
    model.refresh()
    model.browse(.all)
    let rows = model.visible
    let todayRows = Array(rows.prefix(12))
    let upcomingRows = Array(rows.dropFirst(12).prefix(16))
    let todayDates = Dictionary(uniqueKeysWithValues: todayRows.map { ($0.id.uuidString, TaskDate(today)) })
    let upcomingDates = Dictionary(uniqueKeysWithValues: upcomingRows.map { ($0.id.uuidString, TaskDate(tomorrow)) })
    precondition(model.change(todayRows, "schedule", .taskDates(todayDates)), "Failed to schedule Today fixture")
    precondition(model.change(upcomingRows, "schedule", .taskDates(upcomingDates)), "Failed to schedule Upcoming fixture")
    model.browse(.inbox)
    model.layout = .list
    model.rightSidebarVisible = true
    settle(0.3)

    let outline = workspaceDescendants(desktop).compactMap { $0 as? SidebarOutline }.first!
    let probe = WorkspaceTransitionProbe(desktop, model)
    precondition(probe.primaryPane != nil, "Missing primary TaskPane")

    let tour: [(String, () -> Void)] = [
      ("Today", { model.browse(.today) }),
      ("Upcoming", { model.browse(.upcoming) }),
      ("All", { model.browse(.all) }),
      ("Projects", { model.openPortfolio() }),
      ("Calendar", { model.browse(.all); model.openCalendar() }),
      ("Habits", { model.browse(.habits) }),
      ("Inbox", { model.browse(.inbox) }),
    ]

    // Warm every destination, surface and native renderer before measuring.
    var surfaceIdentities: [String: ObjectIdentifier] = [:]
    for (name, action) in tour {
      action()
      settle(0.1)
      _ = probe.sample(checkDestination: true)
      if let pane = probe.primaryPane, let surface = pane.currentSurface {
        let kind = workspaceSurfaceKind(surface)
        if ["calendar", "projects", "habits", "habitHistory"].contains(kind) {
          surfaceIdentities[kind] = ObjectIdentifier(surface)
        }
      }
      precondition(model.error == nil, "Warm \(name) failed: \(model.error ?? "")")
    }
    model.browse(.inbox)
    settle(0.1)
    for layout in [TaskLayout.board, .matrix, .list] {
      model.layout = layout
      settle(0.08)
    }
    func rendererIdentities() -> [String: ObjectIdentifier] {
      guard let pane = probe.primaryPane else { return [:] }
      var result: [String: ObjectIdentifier] = [:]
      for view in pane.rendererHost.subviews {
        if view is TaskListTable { result["list"] = ObjectIdentifier(view) }
        else if view is BoardRoot { result["board"] = ObjectIdentifier(view) }
        else if view is PriorityMatrix { result["matrix"] = ObjectIdentifier(view) }
      }
      return result
    }
    let renderers = rendererIdentities()
    precondition(renderers["list"] != nil && renderers["board"] != nil && renderers["matrix"] != nil,
      "Warm native renderers missing")
    precondition(surfaceIdentities["calendar"] != nil, "Calendar surface was not created")
    precondition(surfaceIdentities["projects"] != nil, "Projects surface was not created")

    // Programmatic sidebar animation: endpoint geometry only.
    func paneWidth(_ pane: TaskPane) -> CGFloat { pane.convert(pane.bounds, to: desktop).width }
    func listWidth(_ pane: TaskPane) -> CGFloat {
      guard let list = pane.rendererHost.subviews.first(where: { $0 is TaskListTable }) else { return 0 }
      return list.convert(list.bounds, to: desktop).width
    }
    func exerciseSidebarAnimation(show: Bool) {
      let pane = probe.primaryPane!
      _ = probe.sample(checkDestination: true)
      let startPane = paneWidth(pane), startList = listWidth(pane)
      model.rightSidebarVisible = show
      drainMainQueue()
      desktop.layoutSubtreeIfNeeded()
      let endPane = paneWidth(pane), endList = listWidth(pane)
      let layoutBaseline = WorkspaceTransitionMetrics.paneLayouts
      let updateBaseline = WorkspaceTransitionMetrics.listUpdates
      var paneWidths = Set<Int>(), listWidths = Set<Int>()
      for _ in 0..<40 {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.0 / 120.0))
        desktop.layoutSubtreeIfNeeded()
        paneWidths.insert(Int(paneWidth(pane).rounded()))
        listWidths.insert(Int(listWidth(pane).rounded()))
        _ = probe.sample(checkDestination: true)
      }
      let allowedPane: Set<Int> = [Int(startPane.rounded()), Int(endPane.rounded())]
      let allowedList: Set<Int> = [Int(startList.rounded()), Int(endList.rounded())]
      precondition(paneWidths.isSubset(of: allowedPane),
        "Sidebar animation produced intermediate pane widths: \(paneWidths) vs \(allowedPane)")
      precondition(listWidths.isSubset(of: allowedList),
        "Sidebar animation produced intermediate list widths: \(listWidths) vs \(allowedList)")
      precondition(WorkspaceTransitionMetrics.paneLayouts == layoutBaseline,
        "Sidebar animation laid out the pane \(WorkspaceTransitionMetrics.paneLayouts - layoutBaseline) times")
      precondition(WorkspaceTransitionMetrics.listUpdates == updateBaseline,
        "Sidebar animation updated the list \(WorkspaceTransitionMetrics.listUpdates - updateBaseline) times")
    }
    model.browse(.inbox)
    settle(0.12)
    exerciseSidebarAnimation(show: false)
    settle(0.22)
    exerciseSidebarAnimation(show: true)
    settle(0.22)

    // Rendering retention: reactivating warm renderers must not reconstruct.
    model.browse(.inbox)
    model.layout = .list
    settle(0.08)
    WorkspaceTransitionMetrics.reset()
    for layout in [TaskLayout.board, .matrix, .list, .board, .list] {
      model.layout = layout
      settle(0.05)
      precondition(probe.sample(checkDestination: true))
    }
    precondition(WorkspaceTransitionMetrics.rendererPreparations == 0,
      "Warm renderer was reconstructed \(WorkspaceTransitionMetrics.rendererPreparations) times")
    let afterLayouts = rendererIdentities()
    precondition(afterLayouts == renderers, "Warm renderer identity changed after layout switching")

    // Rapid destination switching at simulated 60 Hz and 120 Hz frame cadence.
    do {
      WorkspaceTransitionMetrics.reset()
      outline.resetBenchCounters()
      probe.reset()
      for hz in [60, 120] {
        let interval = 1.0 / Double(hz)
        let frames = hz
        var destinationIndex = 0
        for frame in 0..<frames {
          probe.context = "hz=\(hz) frame=\(frame) start"
          if frame % 2 == 0 {
            probe.context = "hz=\(hz) frame=\(frame) action=\(destinationIndex % tour.count)"
            tour[destinationIndex % tour.count].1()
            destinationIndex += 1
            _ = probe.sample(checkDestination: false)
            drainMainQueue()
            desktop.layoutSubtreeIfNeeded()
            probe.context = "hz=\(hz) frame=\(frame) settled"
            _ = probe.sample(checkDestination: true)
          } else {
            _ = probe.sample(checkDestination: true)
          }
          RunLoop.main.run(until: Date(timeIntervalSinceNow: interval))
          desktop.layoutSubtreeIfNeeded()
          probe.context = "hz=\(hz) frame=\(frame) after delay"
          _ = probe.sample(checkDestination: true)
        }
        settle(0.05)
        _ = probe.sample(checkDestination: true)
      }
      precondition(probe.mixedDestinationFrames == 0,
        "Mixed-destination frames: \(probe.mixedDestinationFrames) \(probe.issues)")
      precondition(probe.simultaneousRenderers == 0,
        "Simultaneous visible renderers per pane: \(probe.simultaneousRenderers) \(probe.issues)")
      precondition(probe.competingHeaders == 0,
        "Visible competing headers: \(probe.competingHeaders) \(probe.issues)")
      precondition(probe.staleDestinationSamples == 0,
        "Stale navigation destinations: \(probe.staleDestinationSamples) \(probe.issues)")
      precondition(WorkspaceTransitionMetrics.staleCommitsRejected == 0,
        "Stale navigation commits were generated: \(WorkspaceTransitionMetrics.staleCommitsRejected)")
      precondition(outline.reloadCount == 0,
        "Sidebar reloads during navigation: \(outline.reloadCount)")
      precondition(WorkspaceTransitionMetrics.rendererPreparations == 0,
        "Warm renderer reconstructions: \(WorkspaceTransitionMetrics.rendererPreparations)")
      let p95 = WorkspaceTransitionMetrics.percentile(WorkspaceTransitionMetrics.preparationTimes, 0.95)
      let p50 = WorkspaceTransitionMetrics.percentile(WorkspaceTransitionMetrics.preparationTimes, 0.50)
      precondition(!WorkspaceTransitionMetrics.preparationTimes.isEmpty && p95 <= 5.0,
        String(format: "Warm commit preparation p95 %.2f ms exceeded 5 ms (p50 %.2f, n=%d)",
          p95, p50, WorkspaceTransitionMetrics.preparationTimes.count))
      print(String(format: "PASS warm commit preparation n=%d p50=%.2fms p95=%.2fms (budget <=5ms)",
        WorkspaceTransitionMetrics.preparationTimes.count, p50, p95))

      // Verify cached surfaces retained across the rapid tour.
      for (name, action) in [tour[3], tour[4], tour[5]] {
        action()
        settle(0.06)
        let pane = probe.primaryPane!
        let surface = pane.currentSurface
        let kind = surface.map(workspaceSurfaceKind) ?? "nil"
        if let stored = surfaceIdentities[kind], let surface {
          precondition(ObjectIdentifier(surface) == stored, "\(name) surface was reconstructed")
        } else {
          preconditionFailure("\(name) surface missing (kind=\(kind))")
        }
        precondition(probe.sample(checkDestination: true))
      }
      let finalRenderers = rendererIdentities()
      precondition(finalRenderers == renderers, "Warm renderer reconstructed during destination tour")
    }

    // Display cadence probe: the commit completes before the next frame.
    @MainActor final class FrameLatencyProbe: NSObject {
      let probe: WorkspaceTransitionProbe
      let model: TaskList
      let window: NSWindow
      let tour: [(String, () -> Void)]
      let hz: Int
      var link: CADisplayLink?
      var index = 0
      var pending = false
      var pendingSince: CFTimeInterval = 0
      var pendingToken = 0
      var pendingTicks = 0
      var sinceLast = 0
      var latencies: [Double] = []
      var commitLatencies: [Double] = []
      var frames: [Int] = []
      var timeouts = 0
      var done = false
      let target: Int

      init(probe: WorkspaceTransitionProbe, model: TaskList, window: NSWindow,
        tour: [(String, () -> Void)], hz: Int, target: Int) {
        self.probe = probe
        self.model = model
        self.window = window
        self.tour = tour
        self.hz = hz
        self.target = target
      }

      func start() {
        let link = window.displayLink(target: self, selector: #selector(tick(_:)))
        let rate = Float(hz)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        link.add(to: .main, forMode: .common)
        self.link = link
        let deadline = Date(timeIntervalSinceNow: 6)
        while !done && Date() < deadline {
          RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        link.invalidate()
        self.link = nil
        precondition(done, "Display link probe timed out at \(hz) Hz")
        let elapsed = latencies.sorted()
        let p50 = elapsed.isEmpty ? 0 : elapsed[elapsed.count / 2]
        let p95 = elapsed.isEmpty ? 0 : elapsed[min(elapsed.count - 1, Int(ceil(0.95 * Double(elapsed.count))) - 1)]
        let sortedFrames = frames.sorted()
        let maxFrames = sortedFrames.last ?? 0
        let p95Frames = sortedFrames.isEmpty ? 0 : sortedFrames[min(sortedFrames.count - 1, Int(ceil(0.95 * Double(sortedFrames.count))) - 1)]
        let commits = commitLatencies.sorted()
        let commitP95 = commits.isEmpty ? 0 : commits[min(commits.count - 1, Int(ceil(0.95 * Double(commits.count))) - 1)]
        print(String(format: "PASS display cadence %dHz n=%d latency p50=%.2fms p95=%.2fms commitP95=%.2fms frames p95=%d max=%d restarts=0",
          hz, elapsed.count, p50, p95, commitP95, p95Frames, maxFrames))
        precondition(timeouts == 0, "Navigation never presented at \(hz) Hz: \(timeouts) timeouts")
        precondition(p95Frames <= 1,
          "Destination presentation missed the next display refresh at \(hz) Hz (p95 \(p95Frames) frames)")
      }

      @objc func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        _ = probe.sample(checkDestination: !pending)
        if pending {
          pendingTicks += 1
          if probe.matchesCurrentDestination() {
            let seconds = max(0, now - pendingSince)
            latencies.append(seconds * 1000)
            frames.append(max(1, pendingTicks))
            pending = false
          } else if now - pendingSince > 0.5 {
            timeouts += 1
            pending = false
          }
        }
        guard !pending else { return }
        if index >= target { done = true; return }
        sinceLast += 1
        if sinceLast < 2 { return }
        sinceLast = 0
        pendingToken += 1
        let token = pendingToken
        let actionStart = now
        pendingTicks = 0
        tour[index % tour.count].1()
        DispatchQueue.main.async { [weak self] in
          guard let self, self.pending, self.pendingToken == token else { return }
          self.commitLatencies.append((CACurrentMediaTime() - actionStart) * 1000)
        }
        index += 1
        pending = true
        pendingSince = now
      }
    }

    var displayLatencyPassed = false
    for hz in [60, 120] {
      let maximum = window.screen?.maximumFramesPerSecond ?? 60
      if hz > maximum { continue }
      let latency = FrameLatencyProbe(probe: probe, model: model, window: window,
        tour: tour, hz: hz, target: hz)
      latency.start()
      displayLatencyPassed = true
    }
    if !displayLatencyPassed {
      // Offscreen benches still run the RunLoop cadence gate above.
      print("PASS display cadence skipped (no attached display refresh)")
    }
    precondition(probe.mixedDestinationFrames == 0 && probe.competingHeaders == 0,
      "Display cadence probe observed a mixed or competing frame")

    let p95 = WorkspaceTransitionMetrics.percentile(WorkspaceTransitionMetrics.preparationTimes, 0.95)
    print(String(format: "PASS workspace transitions (mixed=0 competing=0 stale=0 renderers=0 sidebarReloads=0 prepP95=%.2fms)",
      p95))
    print("PASS WorkspaceTransitionBench")
  }
}
