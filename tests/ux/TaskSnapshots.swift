import AppKit

// Relative dates avoid dependence on the host's calendar or date format.
// Record only on the reference Mac with HARU_RECORD_SNAPSHOTS=1.
@MainActor func checkTaskSnapshots() throws {
  let today = Date()
  let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today)!
  let date = TaskDate(today, end: tomorrow)
  let summary = date.label
  for (name, appearanceName, background, textColor) in [
    ("summary-light.png", NSAppearance.Name.aqua, NSColor.white, NSColor.secondaryLabelColor),
    ("summary-dark.png", NSAppearance.Name.darkAqua, NSColor.black, NSColor.secondaryLabelColor),
  ] {
    let appearance = NSAppearance(named: appearanceName)
    var resolvedTextColor = textColor
    appearance?.performAsCurrentDrawingAppearance {
      let foreground = textColor.usingColorSpace(.deviceRGB) ?? textColor
      let surface = background.usingColorSpace(.deviceRGB) ?? background
      let alpha = foreground.alphaComponent
      resolvedTextColor = NSColor(
        deviceRed: foreground.redComponent * alpha + surface.redComponent * (1 - alpha),
        green: foreground.greenComponent * alpha + surface.greenComponent * (1 - alpha),
        blue: foreground.blueComponent * alpha + surface.blueComponent * (1 - alpha),
        alpha: 1)
    }
    let rect = NSRect(x: 0, y: 0, width: 320, height: 76)
    let container = NSView(frame: rect)
    container.wantsLayer = true
    container.layer?.backgroundColor = background.cgColor
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .centerX
    stack.spacing = 8
    stack.translatesAutoresizingMaskIntoConstraints = false
    for _ in 0..<2 {
      let label = NSTextField(labelWithString: summary)
      label.font = NSFont.systemFont(ofSize: 13)
      label.textColor = resolvedTextColor
      stack.addArrangedSubview(label)
    }
    container.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
    ])
    let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
    window.appearance = appearance
    window.contentView = container
    window.display()
    container.layoutSubtreeIfNeeded()
    guard let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil,
      pixelsWide: 640,
      pixelsHigh: 152,
      bitsPerSample: 8,
      samplesPerPixel: 4,
      hasAlpha: true,
      isPlanar: false,
      colorSpaceName: .deviceRGB,
      bytesPerRow: 0,
      bitsPerPixel: 0
    ) else { throw CocoaError(.fileWriteUnknown) }
    bitmap.size = rect.size
    container.cacheDisplay(in: rect, to: bitmap)
    guard let png = bitmap.representation(using: .png, properties: [:])
    else { throw CocoaError(.fileWriteUnknown) }
    let reference = URL(fileURLWithPath: "tests/ux/snapshots").appendingPathComponent(name)
    if ProcessInfo.processInfo.environment["HARU_RECORD_SNAPSHOTS"] == "1" {
      try png.write(to: reference, options: .atomic)
      continue
    }
    // Compare decoded pixels so PNG metadata and compression are irrelevant.
    func pixels(_ data: Data) throws -> [UInt8] {
      guard let rep = NSBitmapImageRep(data: data), let cg = rep.cgImage,
        cg.width == 640, cg.height == 152
      else { throw CocoaError(.fileReadCorruptFile) }
      var result = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
      result.withUnsafeMutableBytes { bytes in
        let context = CGContext(data: bytes.baseAddress, width: cg.width, height: cg.height,
          bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
      }
      return result
    }
    let expected = try pixels(Data(contentsOf: reference))
    let actual = try pixels(png)
    let changed = zip(expected, actual).filter { abs(Int($0) - Int($1)) > 8 }.count
    if changed > actual.count / 1000 {
      try png.write(to: URL(fileURLWithPath: "build/actual-" + name))
      fatalError("Task summary differs from \(name) in \(changed) channels. Inspect build/actual-\(name)")
    }
  }
  print("PASS task summary snapshots")
}

@MainActor func checkScheduleLayout() {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(identifier: "America/New_York")!
  let origin = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8))!
  let axis = ScheduleAxis(calendar: calendar, origin: origin, unit: 32)
  precondition(axis.date(-0.1) == axis.day(-1) && axis.x(axis.day(1)) == 32)
  precondition(axis.day(1).timeIntervalSince(origin) == 23 * 3600)
  func mark(_ id: String, _ start: Int, _ last: Int, _ group: String = "") -> ScheduleMark {
    ScheduleMark(id: id, title: "Review print proofs", start: axis.day(start), last: axis.day(last),
      kind: .work, group: group, heading: group)
  }
  func pack(_ marks: [ScheduleMark], _ collapsed: Set<String> = []) -> ScheduleLayout {
    ScheduleLayout(.init(marks, axis: axis, collapsed: collapsed), axis: axis, pitch: 34)
  }
  let intermediate = ScheduleZoom.visibleDays(31, magnification: 1.25)
  precondition(intermediate == 24.8)
  precondition(ScheduleZoom.visibleDays(intermediate, magnification: 0.8) == 31)
  precondition(ScheduleZoom.visibleDays(31, magnification: 1.01) < 31)
  precondition(ScheduleZoom.visibleDays(31, magnification: 10) == 8)
  precondition(ScheduleZoom.visibleDays(31, magnification: 0.01) == 365)
  let marks = [mark("a", 0, 0), mark("b", 1, 1), mark("c", 10, 10), mark("d", 0, 0)]
  let packed = pack(marks)
  precondition(packed.assignments == pack(marks.reversed()).assignments)
  precondition(packed.assignments["a"] == 0 && packed.assignments["d"] == 1)
  precondition(packed.assignments["c"] == 0 && packed.assignments["b"] == 2)
  // Moving the first task later changes sort order. It must keep its lane
  // when the displaced tasks can still fit in theirs.
  let overlap = pack([mark("a", 0, 0), mark("b", 0, 0), mark("c", 0, 0)])
  let moved = [mark("a", 1, 1), mark("b", 0, 0), mark("c", 0, 0)]
  let shiftedRows = ScheduleLayout(.init(moved, axis: axis, collapsed: []), axis: axis,
    pitch: 34, previous: overlap.assignments)
  precondition(shiftedRows.assignments == overlap.assignments)
  let compacted = ScheduleLayout(.init([mark("b", 0, 0), mark("d", 14, 14)], axis: axis,
    collapsed: []), axis: axis, pitch: 34, previous: ["b": 1, "d": 1])
  precondition(compacted.lanes.count == 1 && compacted.lanes[0].allSatisfy { $0.y == packed.lanes[0][0].y })
  precondition(compacted.assignments == ["b": 0, "d": 0])
  let (newDate, fraction) = axis.anchored(center: 40, scroll: 24, newUnit: 8)
  precondition(CGFloat(axis.index(newDate)) + fraction + 24 / 8 == 1.25)
  let shifted = ScheduleAxis(calendar: calendar, origin: newDate, unit: 8)
  let preview = packed.visible(in: CGRect(x: -100, y: 0, width: 400, height: 300), projectedTo: shifted)
  precondition(preview.count == marks.count)
  for block in preview {
    precondition(block.x == shifted.x(block.mark.start) && block.span == shifted.unit)
    precondition(block.y == packed.lanes[packed.assignments[block.id]!][0].y)
  }
  let reused = ScheduleLayout(packed.prepared, axis: shifted, pitch: 34)
  let fresh = ScheduleLayout(.init(marks, axis: shifted, collapsed: []), axis: shifted, pitch: 34)
  precondition(reused.assignments == fresh.assignments)
  for block in reused.lanes.joined() {
    precondition(block.x == shifted.x(block.mark.start) && block.span == 8)
  }
  var move = ScheduleDrag(source: packed.lanes[0][0], edge: .move, rows: [], first: 0, y: 0, pointer: 3)
  precondition(move.delta(0, axis.unit) == 0 && move.direction(width: 320) == -1)
  move.pointer = 310
  precondition(move.delta(10, axis.unit) == 10 && move.direction(width: 320) == 1)
  let resize = ScheduleDrag(source: packed.lanes[0][0], edge: .leading, rows: [], first: 0, y: 0, pointer: 90)
  precondition(resize.delta(0, axis.unit) == 0)
  let groups = [mark("range", -100, 100, "A"), mark("other", 0, 0, "B")]
  let layout = pack(groups)
  precondition(layout.height == 8 + 2 * (30 + 34 + 12))
  precondition(pack(groups, ["B"]).height == layout.height - 46)
  precondition(layout.visible(in: CGRect(x: 0, y: 0, width: 80, height: 72)).map(\.id) == ["range"])
  for count in [100, 1_000, 10_000] {
    let dense = (0..<count).map { mark(String($0), 0, 0) }
    let clock = ContinuousClock()
    let elapsed = clock.measure {
      let layout = pack(dense)
      precondition(layout.lanes.count == count)
      precondition(layout.visible(in: CGRect(x: 0, y: 0, width: 320, height: 340)).count == 10)
    }
    let prepared = ScheduleLayout.Prepared(dense, axis: axis, collapsed: [])
    let zoomTime = clock.measure {
      let zoomed = ScheduleLayout(prepared, axis: shifted, pitch: 34)
      precondition(zoomed.lanes.count == count)
    }
    print("Timeline zoomed \(count) simultaneous tasks in \(zoomTime)")
    print("Timeline packed \(count) simultaneous tasks in \(elapsed)")
  }
}
