#if os(macOS)
import AppKit

/// Native header alignment regression checks. Geometry is measured from the
/// live window server and compared to the traffic-light axis with a half
/// backing-pixel tolerance; typography baselines are verified both from layout
/// rects and from rendered pixels.
@MainActor enum WindowChromeChecks {
  final class FlippedRoot: NSView {
    override var isFlipped: Bool { true }
  }

  static func tolerance(_ view: NSView) -> CGFloat {
    let scale = max(1, view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1)
    return 0.5 / scale + 0.0001
  }

  private static func nativeCenter(window: NSWindow, root: NSView) -> CGFloat? {
    guard let button = window.standardWindowButton(.closeButton), !button.isHidden,
      button.window === window
    else { return nil }
    let windowRect = button.convert(button.bounds, to: nil)
    let rootRect = root.convert(windowRect, from: nil)
    return root.isFlipped ? rootRect.midY : root.bounds.height - rootRect.midY
  }

  private static func assertAligned(
    _ geometry: WindowChromeGeometry, with native: CGFloat?, in view: NSView, _ label: String
  ) {
    let limit = tolerance(view)
    guard let native else {
      precondition(
        abs(geometry.controlCenterY - WindowChrome.barHeight / 2) <= 0.0001,
        "\(label): unavailable native controls should fall back to the header midpoint")
      return
    }
    precondition(
      abs(geometry.controlCenterY - native) <= limit,
      "\(label): native center \(native) vs measured \(geometry.controlCenterY)")
    precondition(
      abs(geometry.centerY(in: view) - native) <= limit,
      "\(label): projected center \(geometry.centerY(in: view)) vs native \(native)")
    for height in [28.0, 26.0, 24.0, 10.0] as [CGFloat] {
      let frame = geometry.frame(x: 76, width: 28, height: height, in: view)
      precondition(
        abs(frame.midY - native) <= limit,
        "\(label): height \(height) center \(frame.midY) vs native \(native)")
    }
  }

  static func checkWindowGeometry() {
    let root = FlippedRoot(frame: CGRect(x: 0, y: 0, width: 900, height: 640))
    let window = NSWindow(
      contentRect: root.frame,
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.titlebarSeparatorStyle = .none
    window.isReleasedWhenClosed = false
    window.contentView = root
    window.orderBack(nil)
    defer {
      window.orderOut(nil)
      window.contentView = nil
      window.close()
    }
    window.setContentSize(root.frame.size)
    root.layoutSubtreeIfNeeded()

    var geometry = WindowChromeGeometry.measure(window: window, root: root)
    precondition(geometry.headerHeight == WindowChrome.barHeight)
    assertAligned(geometry, with: nativeCenter(window: window, root: root), in: root, "titled")

    // An unflipped container still receives the same top-down center.
    let unflipped = NSView(frame: root.bounds)
    root.addSubview(unflipped)
    if let native = nativeCenter(window: window, root: root) {
      precondition(
        abs(geometry.centerY(in: unflipped) - native) <= tolerance(root),
        "Unflipped container projected \(geometry.centerY(in: unflipped)) vs \(native)")
    }

    // Resizing must keep custom controls on the native traffic-light axis.
    window.setContentSize(CGSize(width: 720, height: 520))
    root.layoutSubtreeIfNeeded()
    geometry = WindowChromeGeometry.measure(window: window, root: root)
    assertAligned(geometry, with: nativeCenter(window: window, root: root), in: root, "resized")

    // Full screen hides the native traffic lights. Simulate that state by
    // hiding all standard titlebar buttons: geometry falls back to the shared
    // midpoint, then returns to the measured axis when they reappear.
    let standardButtons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
      .compactMap { window.standardWindowButton($0) }
    precondition(!standardButtons.isEmpty)
    let savedHidden = standardButtons.map(\.isHidden)
    standardButtons.forEach { $0.isHidden = true }
    let fullscreenGeometry = WindowChromeGeometry.measure(window: window, root: root)
    precondition(
      abs(fullscreenGeometry.controlCenterY - WindowChrome.barHeight / 2) <= 0.0001,
      "Hidden native controls should fall back to header midpoint")
    assertAligned(fullscreenGeometry, with: nil, in: root, "fullscreen fallback")
    for (button, hidden) in zip(standardButtons, savedHidden) { button.isHidden = hidden }
    let restoredGeometry = WindowChromeGeometry.measure(window: window, root: root)
    assertAligned(
      restoredGeometry, with: nativeCenter(window: window, root: root), in: root,
      "fullscreen exit")

    // A window without native titlebar controls (borderless, or full screen
    // where AppKit hides the traffic lights) uses the shared midpoint fallback.
    let borderlessRoot = FlippedRoot(frame: CGRect(x: 0, y: 0, width: 500, height: 320))
    let borderless = NSWindow(
      contentRect: borderlessRoot.frame, styleMask: [.borderless], backing: .buffered,
      defer: false)
    borderless.isReleasedWhenClosed = false
    borderless.contentView = borderlessRoot
    defer {
      borderless.contentView = nil
      borderless.close()
    }
    let fallback = WindowChromeGeometry.measure(window: borderless, root: borderlessRoot)
    assertAligned(fallback, with: nil, in: borderlessRoot, "borderless")

    // Placement stays centered and pixel-aligned on Retina and non-Retina scales.
    let placed = HeaderPlacement.frame(x: 10, centerY: 16, width: 28, height: 28)
    precondition(placed.midY == 16 && placed.minX == 10 && placed.height == 28)
    for scale in [1.0, 2.0] as [CGFloat] {
      let axis: CGFloat = 15.7
      var centers = [CGFloat]()
      for height in [28.0, 26.0, 24.0, 10.0] as [CGFloat] {
        let frame = HeaderPlacement.frame(
          x: 76, centerY: axis, width: 28, height: height, scale: scale)
        precondition(
          abs(frame.midY - axis) <= 0.5 / scale + 0.0001,
          "scale \(scale) height \(height) center \(frame.midY) vs \(axis)")
        let y = frame.minY * scale
        precondition(abs(y - y.rounded()) < 0.0001, "Non-pixel-aligned y \(frame.minY) at \(scale)x")
        centers.append(frame.midY)
      }
      precondition(
        centers.allSatisfy { abs($0 - centers[0]) < 0.0001 },
        "Different control heights disagree at scale \(scale): \(centers)")
    }
  }

  private static func render(_ control: TaskBreadcrumbTitleControl) -> NSBitmapImageRep {
    control.layoutSubtreeIfNeeded()
    guard let rep = control.bitmapImageRepForCachingDisplay(in: control.bounds) else {
      preconditionFailure("Could not allocate bitmap for title control")
    }
    control.cacheDisplay(in: control.bounds, to: rep)
    return rep
  }

  private static func inkBounds(_ rep: NSBitmapImageRep, xRange: Range<CGFloat>) -> (min: Int, max: Int)? {
    let scaleX = CGFloat(rep.pixelsWide) / max(1, rep.size.width)
    let start = max(0, Int((xRange.lowerBound * scaleX).rounded(.down)))
    let end = min(rep.pixelsWide, Int((xRange.upperBound * scaleX).rounded(.up)))
    guard start < end else { return nil }
    var minRow: Int?
    var maxRow: Int?
    for y in 0..<rep.pixelsHigh {
      for x in start..<end {
        guard let color = rep.colorAt(x: x, y: y), color.alphaComponent > 0.1 else { continue }
        minRow = min(minRow ?? y, y)
        maxRow = max(maxRow ?? y, y)
      }
    }
    guard let minRow, let maxRow else { return nil }
    return (minRow, maxRow)
  }

  static func checkBreadcrumbTypography() {
    let height = TaskBreadcrumbStyle.height
    let withID = TaskBreadcrumbTitleControl(
      frame: CGRect(x: 0, y: 0, width: 220, height: height))
    withID.configure(title: "Header", identifier: "HARU-42")
    let titleOnly = TaskBreadcrumbTitleControl(
      frame: CGRect(x: 0, y: 0, width: 220, height: height))
    titleOnly.configure(title: "Header", identifier: nil)

    let layout = withID.textLayout(in: withID.bounds)
    precondition(!layout.identifier.isNull && layout.identifier.width > 0)
    precondition(layout.title.width > 0)
    precondition(layout.identifier.maxX <= layout.title.minX + 0.001)

    // Both fonts share one baseline; plain pill titles use the same formula.
    let titleFont = TaskBreadcrumbStyle.titleFont
    let identifierFont = TaskBreadcrumbStyle.identifierFont
    let identifierBaseline = layout.identifier.minY + identifierFont.ascender
    let titleBaseline = layout.title.minY + titleFont.ascender
    precondition(abs(identifierBaseline - layout.baseline) < 0.001)
    precondition(abs(titleBaseline - layout.baseline) < 0.001)
    let pillTitleHeight = ceil(
      ("Header" as NSString).size(withAttributes: [.font: titleFont]).height)
    let pillBaseline = ((height - pillTitleHeight) / 2).rounded(.toNearestOrAwayFromZero)
      + titleFont.ascender
    precondition(
      abs(pillBaseline - layout.baseline) < 0.001,
      "Breadcrumb baseline \(layout.baseline) vs pill baseline \(pillBaseline)")

    // Rendered pixels: adding an identifier must not shift the title baseline,
    // and the identifier's glyph bottom sits on the same row as the title's.
    let withIDRep = render(withID)
    let titleOnlyRep = render(titleOnly)
    let titleOnlyLayout = titleOnly.textLayout(in: titleOnly.bounds)
    let withTitleInk = inkBounds(
      withIDRep, xRange: layout.title.minX..<(layout.title.minX + min(80, layout.title.width)))
    let titleOnlyInk = inkBounds(
      titleOnlyRep,
      xRange: titleOnlyLayout.title.minX..<(titleOnlyLayout.title.minX + min(80, titleOnlyLayout.title.width)))
    let identifierInk = inkBounds(
      withIDRep,
      xRange: layout.identifier.minX..<(layout.identifier.minX + layout.identifier.width))
    precondition(withTitleInk != nil && titleOnlyInk != nil && identifierInk != nil,
      "Missing rendered glyph ink")
    precondition(
      abs(withTitleInk!.max - titleOnlyInk!.max) <= 1,
      "Title baseline moved by \(withTitleInk!.max - titleOnlyInk!.max) px when identifier was added")
    precondition(
      abs(identifierInk!.max - withTitleInk!.max) <= 1,
      "Identifier bottom \(identifierInk!.max) vs title bottom \(withTitleInk!.max)")

    // Reusing one control with a different title invalidates intrinsic width.
    let before = withID.intrinsicContentSize.width
    withID.configure(title: "Header alignment with a much longer title", identifier: "HARU-42")
    precondition(withID.intrinsicContentSize.width > before)
  }

  static func run() {
    checkWindowGeometry()
    checkBreadcrumbTypography()
    print("PASS window chrome geometry and breadcrumb baseline")
  }
}

/// End-to-end header alignment audit for a mounted Task window. Runs with the
/// workspace transition bench so collection/detail routes, sidebar collapse,
/// accessory toggles, resizing and full screen all exercise the same live tree.
@MainActor enum WindowChromeIntegrationChecks {
  private static func descendants(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(descendants)
  }

  private static func nativeAxis(window: NSWindow, root: NSView) -> CGFloat {
    guard let close = window.standardWindowButton(.closeButton), !close.isHidden,
      close.window === window
    else { return WindowChrome.barHeight / 2 }
    let rect = root.convert(close.convert(close.bounds, to: nil), from: nil)
    return root.isFlipped ? rect.midY : root.bounds.height - rect.midY
  }

  private static func visible(_ view: NSView, in window: NSWindow) -> Bool {
    view.window === window && !view.isHiddenOrHasHiddenAncestor
      && view.visibleRect.width > 0 && view.visibleRect.height > 0
  }

  private static func checkAlignment(
    window: NSWindow, desktop: TaskWindowContent, phase: String
  ) {
    desktop.layoutSubtreeIfNeeded()
    let expected = nativeAxis(window: window, root: desktop)
    let scale = max(1, window.backingScaleFactor)
    let limit = 0.5 / scale + 0.001
    func distanceFromTop(_ view: NSView) -> CGFloat {
      let rect = view.convert(view.bounds, to: desktop)
      return desktop.isFlipped ? rect.midY : desktop.bounds.height - rect.midY
    }
    func verify(_ view: NSView, _ label: String) {
      let center = distanceFromTop(view)
      precondition(
        abs(center - expected) <= limit,
        "\(phase): \(label) center \(center) vs native \(expected) (tol \(limit))")
    }

    // Global navigation controls above the workspace.
    let labels: Set<String> = ["Toggle sidebar", "Back", "Forward", "Search tasks"]
    let controls = descendants(desktop).compactMap { $0 as? DesktopButton }.filter { button in
      guard let label = button.accessibilityLabel(), labels.contains(label) else { return false }
      return visible(button, in: window)
    }
    precondition(!controls.isEmpty, "\(phase): no visible global navigation controls")
    for control in controls {
      verify(control, control.accessibilityLabel() ?? "navigation control")
    }

    // Persistent pane navigation bars.
    let bars = descendants(desktop).compactMap { $0 as? PaneNavigationBar }.filter {
      visible($0, in: window)
    }
    precondition(!bars.isEmpty, "\(phase): no visible pane navigation bar")
    for bar in bars {
      precondition(
        bar.chromeGeometry == desktop.chromeGeometry,
        "\(phase): pane bar geometry \(bar.chromeGeometry) != window \(desktop.chromeGeometry)")
      for child in bar.subviews where !(child is TaskBreadcrumbBar) && visible(child, in: window) {
        verify(child, "bar \(type(of: child))")
      }
      let crumbBars = bar.subviews.compactMap { $0 as? TaskBreadcrumbBar }.filter {
        visible($0, in: window)
      }
      precondition(crumbBars.count == 1, "\(phase): expected one breadcrumb bar, got \(crumbBars.count)")
      for crumbBar in crumbBars {
        let crumbs = crumbBar.subviews.filter { visible($0, in: window) }
        precondition(!crumbs.isEmpty, "\(phase): breadcrumb bar is empty")
        for control in crumbs {
          verify(control, "breadcrumb \(type(of: control))")
        }
        if let title = crumbs.compactMap({ $0 as? TaskBreadcrumbTitleControl }).first {
          let layout = title.textLayout(in: title.bounds)
          let baseline = HeaderTextMetrics.baseline(
            in: title.bounds, referenceFont: TaskBreadcrumbStyle.titleFont)
          precondition(
            abs(layout.baseline - baseline) < 0.001,
            "\(phase): task title baseline drifted")
          if !layout.identifier.isNull && layout.identifier.width > 0 {
            let identifierBaseline =
              layout.identifier.minY + TaskBreadcrumbStyle.identifierFont.ascender
            let titleBaseline = layout.title.minY + TaskBreadcrumbStyle.titleFont.ascender
            precondition(
              abs(identifierBaseline - titleBaseline) < 0.001,
              "\(phase): identifier baseline \(identifierBaseline) != title \(titleBaseline)")
          }
        }
      }
    }

    #if HARU_BENCH
      if let switcher = SidebarLayoutProbe.frames["switcher"] {
        let accessory = descendants(desktop).compactMap { $0 as? TaskAccessorySidebar }.first {
          visible($0, in: window)
        }
        if accessory != nil {
          precondition(
            abs(switcher.midY - expected) <= limit,
            "\(phase): accessory switcher center \(switcher.midY) vs native \(expected)")
        }
      }
    #endif
  }

  /// Drives route, sidebar, accessory, resize and fullscreen transitions and
  /// verifies the native traffic lights, global controls and pane header stay
  /// on one vertical axis with the same persistent header instance.
  static func run(
    window: NSWindow, desktop: TaskWindowContent, model: TaskList,
    settle: (TimeInterval) -> Void
  ) {
    model.browse(.inbox)
    model.layout = .list
    model.selected = nil
    model.highlighted = nil
    settle(0.12)
    guard let pane = descendants(desktop).compactMap({ $0 as? TaskPane }).first(where: {
      $0.w === model
    }) else {
      preconditionFailure("WindowChromeAudit: missing primary TaskPane")
    }
    let bar = pane.navigationBar
    let barID = ObjectIdentifier(bar)
    let initialGeometry = desktop.chromeGeometry
    precondition(
      bar.chromeGeometry == initialGeometry,
      "WindowChromeAudit: navigation bar did not adopt window geometry")
    checkAlignment(window: window, desktop: desktop, phase: "collection")

    // Collection → task detail → collection: same header instance and axis.
    guard let task = model.visible.first(where: { $0.trashed == false }) else {
      preconditionFailure("WindowChromeAudit: no task available for detail route")
    }
    model.selected = task.id
    settle(0.12)
    precondition(model.showsTaskDetail, "WindowChromeAudit: task detail did not open")
    precondition(
      ObjectIdentifier(pane.navigationBar) == barID,
      "WindowChromeAudit: header was replaced when opening task detail")
    checkAlignment(window: window, desktop: desktop, phase: "task detail")
    let detailTitle = descendants(bar).compactMap { $0 as? TaskBreadcrumbTitleControl }.first {
      visible($0, in: window)
    }
    precondition(detailTitle != nil, "WindowChromeAudit: detail task title control missing")
    if let detailTitle, let identifier = detailTitle.identifierText, !identifier.isEmpty {
      let layout = detailTitle.textLayout(in: detailTitle.bounds)
      precondition(!layout.identifier.isNull && layout.identifier.width > 0)
      let idBase = layout.identifier.minY + TaskBreadcrumbStyle.identifierFont.ascender
      let titleBase = layout.title.minY + TaskBreadcrumbStyle.titleFont.ascender
      precondition(
        abs(idBase - titleBase) < 0.001,
        "WindowChromeAudit: detail identifier/title baselines diverge \(idBase) vs \(titleBase)")
    }
    model.selected = nil
    settle(0.12)
    precondition(!model.showsTaskDetail, "WindowChromeAudit: task detail did not close")
    precondition(
      ObjectIdentifier(pane.navigationBar) == barID,
      "WindowChromeAudit: header was replaced returning to collection")
    checkAlignment(window: window, desktop: desktop, phase: "collection return")

    // Sidebar collapse and expansion.
    guard
      let toggle = descendants(desktop).compactMap({ $0 as? DesktopButton }).first(where: {
        $0.accessibilityLabel() == "Toggle sidebar"
      })
    else { preconditionFailure("WindowChromeAudit: sidebar toggle missing") }
    toggle.run()
    settle(0.3)
    checkAlignment(window: window, desktop: desktop, phase: "sidebar collapsed")
    toggle.run()
    settle(0.3)
    checkAlignment(window: window, desktop: desktop, phase: "sidebar expanded")

    // Accessory sidebar toggle.
    guard
      let accessoryToggle = bar.subviews.compactMap({ $0 as? BoardButton }).first(where: {
        ($0.accessibilityLabel() ?? "").contains("contextual sidebar")
      })
    else { preconditionFailure("WindowChromeAudit: contextual sidebar toggle missing") }
    let accessoryWasVisible = model.accessoryVisible
    accessoryToggle.click()
    settle(0.3)
    precondition(
      model.accessoryVisible != accessoryWasVisible,
      "WindowChromeAudit: accessory sidebar toggle did not change visibility")
    checkAlignment(
      window: window, desktop: desktop,
      phase: accessoryWasVisible ? "accessory hidden" : "accessory shown")
    accessoryToggle.click()
    settle(0.3)
    precondition(
      model.accessoryVisible == accessoryWasVisible,
      "WindowChromeAudit: accessory sidebar toggle did not restore visibility")
    checkAlignment(
      window: window, desktop: desktop,
      phase: accessoryWasVisible ? "accessory shown" : "accessory hidden")

    // Window resize keeps the axis and persistent bar.
    let originalFrame = window.frame
    window.setContentSize(CGSize(width: 1180, height: 700))
    settle(0.15)
    precondition(
      ObjectIdentifier(pane.navigationBar) == barID,
      "WindowChromeAudit: header was replaced on resize")
    checkAlignment(window: window, desktop: desktop, phase: "resized")
    window.setFrame(originalFrame, display: false)
    settle(0.15)
    checkAlignment(window: window, desktop: desktop, phase: "resize restored")

    // Full screen entry/exit: hiding the native traffic lights (as full screen
    // does) must move every custom control to the fallback midpoint, and
    // restoring them must return to the measured native axis.
    let trafficButtons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
      .compactMap { window.standardWindowButton($0) }
    let savedHidden = trafficButtons.map(\.isHidden)
    trafficButtons.forEach { $0.isHidden = true }
    NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
    settle(0.15)
    precondition(
      abs(desktop.chromeGeometry.controlCenterY - WindowChrome.barHeight / 2) <= 0.0001,
      "WindowChromeAudit: hidden native controls did not fall back to midpoint")
    checkAlignment(window: window, desktop: desktop, phase: "fullscreen fallback")
    for (button, hidden) in zip(trafficButtons, savedHidden) { button.isHidden = hidden }
    NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
    settle(0.15)
    checkAlignment(window: window, desktop: desktop, phase: "fullscreen exit")

    // Real fullscreen when the window server supports it.
    if !NSScreen.screens.isEmpty {
      window.toggleFullScreen(nil)
      let enterDeadline = Date(timeIntervalSinceNow: 3)
      while !window.styleMask.contains(.fullScreen), Date() < enterDeadline {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        desktop.layoutSubtreeIfNeeded()
      }
      if window.styleMask.contains(.fullScreen) {
        settle(0.3)
        checkAlignment(window: window, desktop: desktop, phase: "fullscreen")
        window.toggleFullScreen(nil)
        let exitDeadline = Date(timeIntervalSinceNow: 3)
        while window.styleMask.contains(.fullScreen), Date() < exitDeadline {
          RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
          desktop.layoutSubtreeIfNeeded()
        }
        precondition(!window.styleMask.contains(.fullScreen), "WindowChromeAudit: full screen exit failed")
        settle(0.3)
        checkAlignment(window: window, desktop: desktop, phase: "fullscreen exit")
      } else {
        print("SKIP fullscreen transition (window server unavailable)")
      }
    }
    precondition(
      ObjectIdentifier(pane.navigationBar) == barID,
      "WindowChromeAudit: header was replaced across window transitions")
    print("PASS window chrome alignment across routes, sidebars, resize and fullscreen")
  }
}
#endif
