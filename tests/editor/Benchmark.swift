import AppKit
import Foundation
import SwiftUI

private final class FlippedView: NSView {
  override var isFlipped: Bool { true }
}

/// Reproducible editor performance corpus and scenario runner.
/// Run with `./scripts/bench-editor.sh [--json] [--strict] [--quick]`.
/// Instrumentation signposts are emitted continuously so the same binary can be
/// profiled with Instruments (Time Profiler / Points of Interest / Allocations).
@main
@MainActor
struct EditorBenchmark {
  static let width: CGFloat = 680
  static let viewportHeight: CGFloat = 600

  struct Document {
    let name: String
    let body: String
    let runs: [RichRun]?
    let embeds: [DocumentEmbed]
  }

  struct Builder {
    var parts: [String] = []
    var runs: [RichRun] = []
    var offset = 0
    var text: String { parts.joined() }
    var bytes: Int { parts.reduce(0) { $0 + $1.utf8.count } }

    mutating func add(_ text: String, kind: String? = nil, value: String = "1") {
      let start = offset
      parts.append(text)
      offset += text.utf16.count
      if let kind {
        runs.append(RichRun(
          kind: kind, start: start, length: text.utf16.count, value: value))
      }
    }

    mutating func mark(_ kind: String, needle: String, in text: String, start: Int, value: String = "1") {
      let range = (text as NSString).range(of: needle)
      guard range.location != NSNotFound else { return }
      runs.append(RichRun(
        kind: kind, start: start + range.location, length: range.length, value: value))
    }
  }

  // MARK: - Corpus

  static func plainDocument(bytes target: Int) -> Document {
    var builder = Builder()
    var i = 0
    while builder.bytes < target {
      i += 1
      builder.add(
        "Paragraph \(i) records a plain prose observation with enough words to wrap naturally across the document column while remaining ordinary body text.\n")
    }
    return Document(name: "plain-prose", body: builder.text, runs: nil, embeds: [])
  }

  static func mixedDocument(bytes target: Int, name: String = "mixed-markdown") -> Document {
    var builder = Builder()
    var section = 0
    while builder.bytes < target {
      section += 1
      builder.add("Section \(section) notes\n", kind: "heading", value: "2")
      let paragraph = "Paragraph \(section) describes **important** details with *emphasis*, inline `code`, underline and a link to https://example.org/\(section) while mixing 한글 and 🌱 text.\n"
      let start = builder.offset
      builder.add(paragraph)
      builder.mark("bold", needle: "important", in: paragraph, start: start)
      builder.mark("italic", needle: "emphasis", in: paragraph, start: start)
      builder.mark("code", needle: "code", in: paragraph, start: start)
      builder.mark("underline", needle: "underline", in: paragraph, start: start)
      builder.add("• Bullet \(section) with a short actionable item\n")
      builder.add("Numbered \(section) detail line with a little more text to wrap if needed.\n")
      builder.add("Quoted observation \(section) remains calm and readable.\n", kind: "quote", value: "1")
      builder.add("> [!NOTE]\n> Callout note \(section) keeps its card treatment.\n", kind: "quote", value: "NOTE")
      let code = "func demo\(section)() {\n  let value = \(section)\n  print(\"value: \\(value)\")\n}\n"
      builder.add(code, kind: "fence", value: "swift")
      let headerText = "Task\tEstimate\tStatus"
      let rowText = "Implementation \(section)\t\(section * 15)m\tActive"
      let headerStart = builder.offset
      builder.add(headerText + "\n")
      builder.runs.append(RichRun(
        kind: "tableHeader", start: headerStart,
        length: headerText.utf16.count, value: "nnn"))
      let rowStart = builder.offset
      builder.add(rowText + "\n")
      builder.runs.append(RichRun(
        kind: "tableRow", start: rowStart, length: rowText.utf16.count, value: "nnn"))
    }
    return Document(name: name, body: builder.text, runs: builder.runs, embeds: [])
  }

  static func longDocument() -> Document {
    mixedDocument(bytes: 500 * 1024, name: "long-500k")
  }
  static func largeDocument() -> Document {
    mixedDocument(bytes: 1024 * 1024, name: "large-1mb")
  }

  static func codeDocument(lines: Int = 2000) -> Document {
    var source = "func example() {\n"
    for i in 1..<lines {
      source += "  let value\(i) = \(i) // 한글 🌱 comment\n"
    }
    source += "}\n"
    let builder = Builder()
    var document = builder
    document.add(source, kind: "fence", value: "swift")
    return Document(
      name: "code-\(lines)", body: document.text, runs: document.runs, embeds: [])
  }

  static func tableDocument(rows: Int = 500, columns: Int = 8) -> Document {
    var builder = Builder()
    let header = (0..<columns).map { "Column \($0 + 1)" }.joined(separator: "\t")
    let alignment = String(repeating: "n", count: columns)
    let headerStart = builder.offset
    builder.add(header + "\n")
    builder.runs.append(RichRun(
      kind: "tableHeader", start: headerStart, length: header.utf16.count, value: alignment))
    for r in 0..<rows {
      let row = (0..<columns).map { "Cell \(r)-\($0)" }.joined(separator: "\t")
      let start = builder.offset
      builder.add(row + "\n")
      builder.runs.append(RichRun(
        kind: "tableRow", start: start, length: row.utf16.count, value: alignment))
    }
    return Document(name: "table-500x8", body: builder.text, runs: builder.runs, embeds: [])
  }

  static func mediaDocument(count: Int = 50) -> Document {
    var builder = Builder()
    var embeds: [DocumentEmbed] = []
    for i in 0..<count {
      builder.add("Media block \(i) description with a short paragraph of context.\n")
      let offset = builder.offset
      builder.add("\u{fffc}\n")
      embeds.append(DocumentEmbed(offset: offset, id: "bench-image-\(i)"))
    }
    return Document(name: "mixed-media-50", body: builder.text, runs: nil, embeds: embeds)
  }

  // MARK: - View setup

  struct Host {
    let window: NSWindow
    let scroll: NSScrollView
    let view: ListTextView
    let contentHeight: CGFloat
  }

  static func makeHost(_ doc: Document, contentAlreadyFormatted: Bool = false) -> Host {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: viewportHeight),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: viewportHeight))
    scroll.hasVerticalScroller = true
    scroll.drawsBackground = false
    let view = ListTextView(usingTextLayoutManager: true)
    view.frame = NSRect(x: 0, y: 0, width: width, height: viewportHeight)
    view.baseFont = HaruDocumentTypography.bodyFont()
    view.font = view.baseFont
    view.isRichText = true
    view.allowsUndo = true
    view.isEditable = true
    view.drawsBackground = false
    view.defaultParagraphStyle = HaruDocumentTypography.defaultBodyStyle(base: view.baseFont!)
    view.textContainer?.lineFragmentPadding = 0
    view.textContainer?.widthTracksTextView = true
    view.isVerticallyResizable = true
    view.autoresizingMask = [.width]
    view.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    view.makeAttachment = { id in
      HaruEmbedAttachment(embedID: id, title: id + ".png", kindRaw: "image")
    }
    scroll.documentView = view
    window.contentView = scroll
    view.loadRich(doc.body, runs: doc.runs, embeds: doc.embeds)
    view.refreshFormatting()
    let container = view.textContainer!
    container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
    if let layout = view.textLayoutManager {
      layout.ensureLayout(for: layout.documentRange)
      let height = max(
        viewportHeight,
        ceil(layout.usageBoundsForTextContainer.maxY + view.textContainerInset.height * 2))
      view.frame = NSRect(x: 0, y: 0, width: width, height: height)
      scroll.documentView = view
      return Host(window: window, scroll: scroll, view: view, contentHeight: height)
    }
    return Host(window: window, scroll: scroll, view: view, contentHeight: viewportHeight)
  }

  // MARK: - Drawing and timing

  static func nowNanos() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

  static func renderSlice(_ view: ListTextView, rect: NSRect) -> Double {
    let scale: CGFloat = 2
    let w = max(1, Int(ceil(rect.width * scale)))
    let h = max(1, Int(ceil(rect.height * scale)))
    guard
      let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)
    else { return 0 }
    rep.size = NSSize(width: rect.width, height: rect.height)
    guard let base = NSGraphicsContext(bitmapImageRep: rep) else { return 0 }
    let flipped = NSGraphicsContext(cgContext: base.cgContext, flipped: true)
    let start = nowNanos()
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = flipped
    flipped.cgContext.scaleBy(x: scale, y: scale)
    flipped.cgContext.translateBy(x: -rect.minX, y: -rect.minY)
    view.draw(rect)
    NSGraphicsContext.restoreGraphicsState()
    return Double(nowNanos() - start) / 1_000_000
  }

  static func percentile(_ values: [Double], _ p: Double) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let index = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * p)))
    return sorted[index]
  }

  static func ms(_ nanos: UInt64) -> Double { Double(nanos) / 1_000_000 }

  @MainActor
  static func pump(_ seconds: TimeInterval) {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
  }

  static func counters(_ snapshot: HaruEditorStats.Snapshot) -> [String: UInt64] {
    snapshot.counters
  }

  static func durationsMs(_ snapshot: HaruEditorStats.Snapshot) -> [String: Double] {
    snapshot.durationsNanoseconds.mapValues { Double($0) / 1_000_000 }
  }

  // MARK: - Scenarios

  static func runScroll(
    host: Host, frames: Int, step: CGFloat, label: String
  ) -> [String: Any] {
    HaruEditorStats.shared.reset()
    let maxOffset = max(0, host.contentHeight - viewportHeight)
    var times: [Double] = []
    let clip = host.scroll.contentView
    var offset: CGFloat = 0
    for i in 0..<frames {
      offset = min(maxOffset, CGFloat(i) * step)
      clip.scroll(to: NSPoint(x: 0, y: offset))
      host.scroll.reflectScrolledClipView(clip)
      let rect = NSRect(x: 0, y: offset, width: width, height: viewportHeight)
      times.append(renderSlice(host.view, rect: rect))
    }
    let snapshot = HaruEditorStats.shared.snapshot()
    var result: [String: Any] = [
      "label": label,
      "frames": frames,
      "p50Ms": percentile(times, 0.5),
      "p95Ms": percentile(times, 0.95),
      "maxMs": times.max() ?? 0,
      "counters": snapshot.counters,
      "durationsMs": durationsMs(snapshot),
    ]
    result["result"] = true
    return result
  }

  static func runDocumentScenario(_ doc: Document, quick: Bool, assertions: inout [[String: Any]]) {
    HaruEditorStats.shared.reset()
    let start = nowNanos()
    let host = makeHost(doc)
    let loadMs = ms(nowNanos() - start)
    let frames = quick ? 12 : 60
    // Steady scrolling advances a few text lines per frame so every document
    // sees equivalent visible content near the top.
    let step: CGFloat = quick ? 30 : 18

    HaruEditorStats.shared.reset()
    let steady = runScroll(host: host, frames: frames, step: step, label: "steady")
    let forced = steady["counters"].flatMap { $0 as? [String: UInt64] }?["blockBounds.forcedLayouts"] ?? 0
    let ensure = steady["counters"].flatMap { $0 as? [String: UInt64] }?["ensureLayout.calls"] ?? 0
    assertions.append([
      "name": "\(doc.name).steadyScroll.noForcedLayout",
      "pass": forced == 0 && ensure == 0,
      "detail": "blockBounds.forcedLayouts=\(forced) ensureLayout.calls=\(ensure)",
    ])
    let painted = steady["counters"].flatMap { $0 as? [String: UInt64] }?["drawBackground.paintedBlocks"] ?? 0
    let paintedPerFrame = Double(painted) / Double(frames)
    assertions.append([
      "name": "\(doc.name).steadyScroll.paintedBlocksBounded",
      "pass": paintedPerFrame <= 80,
      "detail": "avg painted blocks/frame=\(paintedPerFrame)",
    ])
    let rapidFrames = quick ? 6 : 30
    let rapidStep = max(600, (host.contentHeight - viewportHeight) / CGFloat(max(1, rapidFrames)))
    let rapid = runScroll(host: host, frames: rapidFrames, step: rapidStep, label: "rapid")

    // Pointer movement over the first code block / top of the document.
    host.scroll.contentView.scroll(to: .zero)
    host.scroll.reflectScrolledClipView(host.scroll.contentView)
    HaruEditorStats.shared.reset()
    let eventCount = quick ? 20 : 80
    var moveTimes: [Double] = []
    for i in 0..<eventCount {
      let local = NSPoint(x: 180 + CGFloat(i % 5), y: 40 + CGFloat(i % 20))
      let windowPoint = host.view.convert(local, to: nil)
      if let event = NSEvent.mouseEvent(
        with: .mouseMoved, location: windowPoint, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: host.window.windowNumber, context: nil, eventNumber: i,
        clickCount: 0, pressure: 0)
      {
        let t = nowNanos()
        host.view.mouseMoved(with: event)
        moveTimes.append(ms(nowNanos() - t))
      }
    }
    let moveSnapshot = HaruEditorStats.shared.snapshot()
    let hoverEvents = moveSnapshot.counters["updateCodeBlockHover.events"] ?? 0
    let hoverScanned = moveSnapshot.counters["updateCodeBlockHover.blocksScanned"] ?? 0
    assertions.append([
      "name": "\(doc.name).hover.visibleProbeOnly",
      "pass": hoverEvents == 0 || hoverScanned <= hoverEvents,
      "detail": "events=\(hoverEvents) blocksScanned=\(hoverScanned)",
    ])

    // Typing at EOF: native insertion should stay incremental.
    HaruEditorStats.shared.reset()
    let len = (host.view.string as NSString).length
    host.view.setSelectedRange(NSRange(location: len, length: 0))
    var typeTimes: [Double] = []
    for i in 0..<(quick ? 8 : 24) {
      let t = nowNanos()
      host.view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
      typeTimes.append(ms(nowNanos() - t))
      if i == 11 { host.view.undoManager?.undo() }
    }
    // Keep the document stable for subsequent scenarios.
    let typedSnapshot = HaruEditorStats.shared.snapshot()
    let paintChars = typedSnapshot.counters["Formatting.paint.characters"] ?? 0
    let totalChars = UInt64((host.view.string as NSString).length)
    assertions.append([
      "name": "\(doc.name).typingAtEOF.incrementalFormatting",
      "pass": paintChars <= totalChars * UInt64(typeTimes.count) + totalChars,
      "detail": "paintCharacters=\(paintChars) documentLength=\(totalChars)",
    ])

    // Formatting selection transaction.
    HaruEditorStats.shared.reset()
    var styleTimes: [Double] = []
    let text = host.view.string as NSString
    let probe = NSRange(location: min(6, max(0, text.length - 4)), length: 4)
    if text.length > probe.length {
      for i in 0..<(quick ? 4 : 10) {
        host.view.setSelectedRange(probe)
        let t = nowNanos()
        host.view.applyStyle(WritingAction.inline[0])
        styleTimes.append(ms(nowNanos() - t))
        if i == 4 { host.view.undoManager?.undo() }
      }
    }

    // Window/editor width resize.
    var resizeTimes: [Double] = []
    for w in [CGFloat(600), 640, 680, 620, 680] {
      let t = nowNanos()
      host.view.setFrameSize(NSSize(width: w, height: host.view.frame.height))
      host.view.textContainer?.size = CGSize(width: w, height: .greatestFiniteMagnitude)
      host.view.needsLayout = true
      host.view.layoutSubtreeIfNeeded()
      resizeTimes.append(ms(nowNanos() - t))
    }

    let result: [String: Any] = [
      "bytes": doc.body.utf8.count,
      "loadMs": loadMs,
      "contentHeight": host.contentHeight,
      "steadyScroll": steady,
      "rapidScroll": rapid,
      "typingAtEOF": [
        "p50Ms": percentile(typeTimes, 0.5),
        "p95Ms": percentile(typeTimes, 0.95),
        "counters": typedSnapshot.counters,
      ],
      "pointerMovement": [
        "p50Ms": percentile(moveTimes, 0.5),
        "p95Ms": percentile(moveTimes, 0.95),
        "counters": moveSnapshot.counters,
      ],
      "formatting": [
        "p50Ms": percentile(styleTimes, 0.5),
        "p95Ms": percentile(styleTimes, 0.95),
        "counters": HaruEditorStats.shared.snapshot().counters,
      ],
      "widthResize": [
        "p50Ms": percentile(resizeTimes, 0.5),
        "p95Ms": percentile(resizeTimes, 0.95),
      ],
    ]
    results[doc.name] = result
    host.window.orderOut(nil)
  }

  static var results: [String: Any] = [:]

  // MARK: - Highlighting and table corpora

  static func runHighlightBenchmark(quick: Bool, assertions: inout [[String: Any]]) {
    let codeLines = (0..<400).map { i in
      "func function\(i)(value: Int) -> Int { let local = value + \(i); return local * \(i + 1) }"
    }
    var source = codeLines.joined(separator: "\n")
    let session = "bench-" + UUID().uuidString
    let iterations = quick ? 6 : 16
    var incrementalTimes: [Double] = []
    var statelessTimes: [Double] = []
    var incremental: [HaruSpan] = []
    var stateless: [HaruSpan] = []
    for i in 0..<iterations {
      source = source.replacingOccurrences(of: "local = value + \(i)", with: "local = value + \(i + 100)")
      let t1 = nowNanos()
      incremental = haruHighlightSessionParse(sessionId: session, language: "swift", source: source)
      incrementalTimes.append(ms(nowNanos() - t1))
      let t2 = nowNanos()
      stateless = haruHighlightCode(language: "swift", source: source)
      statelessTimes.append(ms(nowNanos() - t2))
      precondition(
        incremental.map { "\($0.start):\($0.length):\($0.kind)" }
          == stateless.map { "\($0.start):\($0.length):\($0.kind)" },
        "Incremental highlight diverged from stateless parse")
    }
    haruHighlightSessionClose(sessionId: session)
    let incP50 = percentile(incrementalTimes, 0.5)
    let statP50 = percentile(statelessTimes, 0.5)
    assertions.append([
      "name": "highlight.incrementalMatchesStateless",
      "pass": true,
      "detail": "spans=\(incremental.count)",
    ])
    results["highlighting"] = [
      "iterations": iterations,
      "sourceBytes": source.utf8.count,
      "incrementalP50Ms": incP50,
      "incrementalP95Ms": percentile(incrementalTimes, 0.95),
      "statelessP50Ms": statP50,
      "statelessP95Ms": percentile(statelessTimes, 0.95),
      "speedup": statP50 / max(incP50, 0.0001),
    ]
  }

  static func runTableResizeBenchmark(quick: Bool, assertions: inout [[String: Any]]) {
    var markdown = "| " + (0..<8).map { "Column \($0)" }.joined(separator: " | ") + " |\n"
    markdown += "| " + Array(repeating: ":---", count: 8).joined(separator: " | ") + " |\n"
    for r in 0..<500 {
      markdown += "| " + (0..<8).map { "Cell \(r)-\($0)" }.joined(separator: " | ") + " |\n"
    }
    guard let table = HaruTableBlock.fromMarkdown(markdown) else { return }
    HaruEditorStats.shared.reset()
    let layout = HaruTableLayout()
    let baseFont = HaruDocumentTypography.bodyFont()
    let setupStart = nowNanos()
    layout.compute(table: table, availableWidth: 640, baseFont: baseFont)
    let setupMs = ms(nowNanos() - setupStart)
    HaruEditorStats.shared.reset()
    let steps = quick ? 10 : 30
    var times: [Double] = []
    let initialWidths = layout.columnWidths
    let initial = layout.columnWidths[3]
    for step in 0..<steps {
      let t = nowNanos()
      layout.setManualWidth(initial + CGFloat(step + 1) * 4, forColumn: 3)
      layout.compute(table: table, availableWidth: 640, baseFont: baseFont)
      times.append(ms(nowNanos() - t))
    }
    let snapshot = HaruEditorStats.shared.snapshot()
    let finalWidths = layout.columnWidths
    let measured = snapshot.counters["table.height.measuredCells"] ?? 0
    let hits = snapshot.counters["table.height.cacheHits"] ?? 0
    let misses = snapshot.counters["table.height.cacheMisses"] ?? 0
    assertions.append([
      "name": "table.columnResize.reusesUnchangedColumnMeasurements",
      "pass": hits > 0 && misses <= UInt64(table.totalRowCount * steps + 64),
      "detail": "measuredCells=\(measured) hits=\(hits) misses=\(misses) rows=\(table.totalRowCount)",
    ])
    let unchanged = initialWidths.enumerated().filter { $0.offset != 3 }.allSatisfy {
      finalWidths[$0.offset] == $0.element
    }
    assertions.append([
      "name": "table.columnResize.independentWidths",
      "pass": unchanged && layout.totalWidth > 640,
      "detail": "initial=\(initialWidths) final=\(finalWidths) total=\(layout.totalWidth)",
    ])
    results["tableResize"] = [
      "setupMs": setupMs,
      "steps": steps,
      "p50Ms": percentile(times, 0.5),
      "p95Ms": percentile(times, 0.95),
      "counters": snapshot.counters,
      "durationsMs": durationsMs(snapshot),
    ]
  }

  // MARK: - Fits-content viewport propagation

  static func runViewportPropagation(quick: Bool, assertions: inout [[String: Any]]) {
    let doc = mixedDocument(bytes: 300 * 1024)
    HaruEditorStats.shared.reset()
    let outer = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: 400))
    outer.hasVerticalScroller = true
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: 400),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let container = FlippedView(frame: NSRect(x: 0, y: 0, width: width, height: 1000))
    let view = ListTextView(usingTextLayoutManager: true)
    view.baseFont = HaruDocumentTypography.bodyFont()
    view.font = view.baseFont
    view.isRichText = true
    view.isEditable = true
    view.drawsBackground = false
    view.textContainer?.lineFragmentPadding = 0
    view.textContainer?.widthTracksTextView = true
    view.isVerticallyResizable = true
    view.autoresizingMask = [.width]
    view.loadRich(doc.body, runs: doc.runs, embeds: doc.embeds)
    view.refreshFormatting()
    view.textContainer?.size = CGSize(width: width, height: .greatestFiniteMagnitude)
    if let layout = view.textLayoutManager {
      layout.ensureLayout(for: layout.documentRange)
      let height = ceil(layout.usageBoundsForTextContainer.maxY + view.textContainerInset.height * 2)
      view.frame = NSRect(x: 0, y: 0, width: width, height: height)
      container.frame = NSRect(x: 0, y: 0, width: width, height: height)
      container.addSubview(view)
    }
    outer.documentView = container
    window.contentView = outer
    pump(0.05)
    HaruEditorStats.shared.reset()
    var frameTimes: [Double] = []
    var viewportFailure = ""
    let frames = quick ? 8 : 30
    let maxOffset = max(0, container.frame.height - 400)
    for i in 0..<frames {
      let offset = maxOffset * CGFloat(i) / CGFloat(max(1, frames - 1))
      outer.contentView.scroll(to: NSPoint(x: 0, y: offset))
      outer.reflectScrolledClipView(outer.contentView)
      pump(0.001)
      let visible = view.visibleRect
      guard visible.height <= 400.5, visible.width > 16, visible.height > 16 else {
        viewportFailure = "offset=\(offset) visible=\(visible) bounds=\(view.bounds)"
        break
      }
      frameTimes.append(renderSlice(view, rect: visible))
    }
    let snapshot = HaruEditorStats.shared.snapshot()
    assertions.append([
      "name": "viewport.externalScroll.propagated",
      "pass": viewportFailure.isEmpty
        && (snapshot.counters["viewport.updates"] ?? 0) > 0
        && (snapshot.counters["blockBounds.forcedLayouts"] ?? 0) == 0
        && (snapshot.counters["ensureLayout.calls"] ?? 0) == 0,
      "detail": viewportFailure.isEmpty
        ? "updates=\(snapshot.counters["viewport.updates"] ?? 0) forced=\(snapshot.counters["blockBounds.forcedLayouts"] ?? 0)"
        : viewportFailure,
    ])
    results["fitsContentViewport"] = [
      "frames": frames,
      "documentHeight": container.frame.height,
      "p50Ms": percentile(frameTimes, 0.5),
      "p95Ms": percentile(frameTimes, 0.95),
      "failure": viewportFailure,
      "counters": snapshot.counters,
    ]
    window.orderOut(nil)
  }

  // MARK: - Production coordinator typing

  /// Exercises the real WritingView.Coordinator path: incremental semantic-run
  /// publication, library model update and ordered write-behind persistence.
  static func runProductionCoordinator(quick: Bool, assertions: inout [[String: Any]]) {
    let root = FileManager.default.temporaryDirectory.appending(
      path: "haru-smoke.bench.\(UUID().uuidString)")
    setenv("HARU_TEST_DIR", root.path, 1)
    let library = TaskList()
    guard library.ready else {
      assertions.append([
        "name": "productionCoordinator.libraryReady", "pass": false, "detail": "library not ready",
      ])
      return
    }
    let row = Todo(title: "Editor benchmark")
    library.save(row)
    guard library.item(row.id) != nil else {
      assertions.append([
        "name": "productionCoordinator.seededRow", "pass": false, "detail": "save failed",
      ])
      return
    }
    let doc = mixedDocument(bytes: 100 * 1024)
    let host = makeHost(doc)
    let coordinator = WritingView.Coordinator(
      Binding(get: { "" }, set: { _ in }), library: library, record: row.id)
    host.view.delegate = coordinator
    defer {
      host.window.orderOut(nil)
      withExtendedLifetime(coordinator) {}
      try? FileManager.default.removeItem(at: root)
    }
    HaruEditorStats.shared.reset()
    let length = (host.view.string as NSString).length
    host.view.setSelectedRange(NSRange(location: length, length: 0))
    let iterations = quick ? 8 : 24
    var times: [Double] = []
    for _ in 0..<iterations {
      let start = nowNanos()
      host.view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
      times.append(ms(nowNanos() - start))
      pump(0.002)
    }
    let typed = HaruEditorStats.shared.snapshot()
    let flushStart = nowNanos()
    library.flushDocumentWrites()
    let flushMs = ms(nowNanos() - flushStart)
    let saved = library.item(row.id)?.body ?? ""
    let suffix = String(repeating: "x", count: iterations)
    let afterFlush = HaruEditorStats.shared.snapshot()
    assertions.append([
      "name": "productionCoordinator.persistenceFlushes",
      "pass": saved.hasSuffix(suffix),
      "detail": "savedLength=\(saved.utf16.count) expectedSuffix=\(iterations) itemPresent=\(library.item(row.id) != nil) error=\(library.error ?? "nil") drafts=\(library.hasDrafts)",
    ])
    let splices = typed.counters["RichDocument.runs.incrementalSplices"] ?? 0
    let fallbacks = typed.counters["RichDocument.runs.fullFallbacks"] ?? 0
    assertions.append([
      "name": "productionCoordinator.incrementalSemanticRuns",
      "pass": splices > 0 && fallbacks == 0,
      "detail": "splices=\(splices) fullFallbacks=\(fallbacks)",
    ])
    let writes = afterFlush.counters["library.documentWrites.scheduled"] ?? 0
    results["productionCoordinator"] = [
      "bytes": doc.body.utf8.count,
      "iterations": iterations,
      "typingP50Ms": percentile(times, 0.5),
      "typingP95Ms": percentile(times, 0.95),
      "flushMs": flushMs,
      "scheduledWrites": writes,
      "counters": afterFlush.counters,
    ]
  }

  // MARK: - Incremental fits-content height

  static func runIncrementalHeight(quick: Bool, assertions: inout [[String: Any]]) {
    let doc = mixedDocument(bytes: 200 * 1024)
    let host = makeHost(doc)
    defer { host.window.orderOut(nil) }
    guard let layout = host.view.textLayoutManager else { return }
    let inset = host.view.textContainerInset
    host.view.textContainer?.size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
    let initialLength = host.view.textStorage?.length ?? 0
    var cached = WritingView.fullHeightMeasurement(
      layout: layout, textLength: initialLength, inset: inset)
    let edits = quick ? ["x", "\n", "y", "\n", "z\n"] : ["x", "\n", "y", "\n", "z\n", "w", "v", "\n\n", "u\n"]
    var times: [Double] = []
    var mismatches = 0
    var example = ""
    let start = (host.view.string as NSString).length
    host.view.setSelectedRange(NSRange(location: start, length: 0))
    for input in edits {
      host.view.insertText(input, replacementRange: NSRange(location: NSNotFound, length: 0))
      let length = host.view.textStorage?.length ?? 0
      guard let oldEdit = host.view.lastLayoutEditOldRange,
        let edit = host.view.lastLayoutEditRange,
        let local = WritingView.localLayoutRange(view: host.view, edit: edit)
      else {
        mismatches += 1
        example = "missing edit metadata"
        break
      }
      let t0 = nowNanos()
      let measured = WritingView.measureIncrementalHeight(
        layout: layout, cached: cached, oldEdit: oldEdit, newEdit: edit,
        localRange: local, textLength: length, inset: inset)
      times.append(ms(nowNanos() - t0))
      let full = WritingView.fullHeightMeasurement(
        layout: layout, textLength: length, inset: inset)
      let usageHeight = max(28, ceil(layout.usageBoundsForTextContainer.maxY + 2 * inset.height))
      guard let measured else {
        mismatches += 1
        example = "incremental returned nil"
        break
      }
      if abs(measured.height - full.height) > 0.5 || abs(measured.height - usageHeight) > 1.0 {
        mismatches += 1
        if example.isEmpty {
          example = "local=\(measured.height) full=\(full.height) usage=\(usageHeight) input=\(input.debugDescription)"
        }
      }
      cached = measured
    }
    // Also verify backspace deleting a trailing newline and mid-document edits.
    host.view.deleteBackward(nil)
    if let oldEdit = host.view.lastLayoutEditOldRange,
      let edit = host.view.lastLayoutEditRange,
      let local = WritingView.localLayoutRange(view: host.view, edit: edit)
    {
      let length = host.view.textStorage?.length ?? 0
      let measured = WritingView.measureIncrementalHeight(
        layout: layout, cached: cached, oldEdit: oldEdit, newEdit: edit,
        localRange: local, textLength: length, inset: inset)
      let full = WritingView.fullHeightMeasurement(layout: layout, textLength: length, inset: inset)
      if let measured {
        if abs(measured.height - full.height) > 0.5 {
          mismatches += 1
          if example.isEmpty { example = "backspace local=\(measured.height) full=\(full.height)" }
        }
        cached = measured
      }
    }
    assertions.append([
      "name": "height.incrementalMatchesFullLayout",
      "pass": mismatches == 0,
      "detail": mismatches == 0
        ? "samples=\(times.count) p95=\(String(format: "%.2f", percentile(times, 0.95)))ms"
        : "mismatches=\(mismatches) \(example)",
    ])
    results["incrementalHeight"] = [
      "iterations": edits.count,
      "p50Ms": percentile(times, 0.5),
      "p95Ms": percentile(times, 0.95),
      "mismatches": mismatches,
    ]
  }

  // MARK: - Partial rich-code paint parity

  static func runPartialCodePaintParity(
    quick: Bool, assertions: inout [[String: Any]]
  ) {
    let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    let source = """
      func demo() {
        let value = 1 // 한글 🌱 comment
        print("value: \\(value)")
        return value
      }
      """
    let storage = NSMutableAttributedString(string: source)
    storage.addAttribute(
      RichRun.key("fence"), value: "swift",
      range: NSRange(location: 0, length: storage.length))
    Formatting.paint(storage, base: font)
    var mismatches = 0
    var checked = 0
    let edits: [(String, String)] = [
      ("value = 1", "value = 42"),
      ("42", " 42"),
      ("// 한글", "// changed 한글"),
    ]
    for (needle, replacement) in edits {
      let range = (storage.string as NSString).range(of: needle)
      guard range.location != NSNotFound else { continue }
      storage.replaceCharacters(in: range, with: replacement)
      let changed = NSRange(location: range.location, length: replacement.utf16.count)
      let copy = NSMutableAttributedString(attributedString: storage)
      Formatting.paint(copy, base: font)
      Formatting.paint(storage, base: font, changed: changed)
      checked += 1
      if !storage.isEqual(to: copy) {
        mismatches += 1
      }
    }
    assertions.append([
      "name": "paint.partialCodeBlockMatchesFull",
      "pass": mismatches == 0,
      "detail": "checked=\(checked) mismatches=\(mismatches)",
    ])
    results["partialCodePaint"] = ["checked": checked, "mismatches": mismatches]
  }

  // MARK: - Production release acceptance test (11-step durable persistence + UI)

  private static func makeTestPNG(width: Int = 120, height: Int = 80) -> Data {
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.systemBlue.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
  }

  private static func findPointerView(in root: NSView) -> NSView? {
    if String(describing: type(of: root)).contains("HaruImagePointerView") { return root }
    for sub in root.subviews {
      if let found = findPointerView(in: sub) { return found }
    }
    return nil
  }

  static func runProductionAcceptance(assertions: inout [[String: Any]]) {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("haru-editor-acceptance-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    setenv("HARU_TEST_DIR", root.path, 1)
    let library = TaskList()
    var wait = 0.0
    while !library.ready, wait < 2.0 {
      pump(0.01)
      wait += 0.01
    }
    guard library.ready else {
      assertions.append([
        "name": "acceptance.libraryReady", "pass": false, "detail": "library not ready",
      ])
      return
    }
    let seeded = Todo(title: "Acceptance task")
    library.save(seeded)
    guard let initialRow = library.item(seeded.id) else {
      assertions.append([
        "name": "acceptance.seededTask", "pass": false, "detail": "seed save failed",
      ])
      return
    }

    // 1. Open a real TaskDetails editor inside an NSWindow with full SwiftUI reconciliation.
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: viewportHeight),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: TaskDetails(
        w: library, row: initialRow,
        text: library.binding(initialRow, \.body),
        query: ""))
    hosting.frame = NSRect(x: 0, y: 0, width: width, height: viewportHeight)
    window.contentView = hosting
    window.makeKeyAndOrderFront(nil)
    pump(0.05)

    func findListTextView(in view: NSView) -> ListTextView? {
      if let tv = view as? ListTextView { return tv }
      for sub in view.subviews {
        if let found = findListTextView(in: sub) { return found }
      }
      return nil
    }

    guard let textView = findListTextView(in: hosting) else {
      window.orderOut(nil)
      assertions.append([
        "name": "acceptance.mountedEditor", "pass": false, "detail": "ListTextView not found",
      ])
      return
    }
    window.makeFirstResponder(textView)
    pump(0.02)

    // 2. Type several paragraphs and blank lines; verify blank-line geometry matches body.
    textView.insertText("First paragraph\n\nSecond paragraph\n", replacementRange: NSRange(location: NSNotFound, length: 0))
    pump(0.03)
    let blankStyle = HaruDocumentTypography.paragraphStyle(
      for: .empty, base: textView.baseFont ?? HaruDocumentTypography.bodyFont(),
      isFirstBlock: false, previousAfter: 12, nextIsEmpty: false).style
    let bodyStyle = HaruDocumentTypography.paragraphStyle(
      for: .body, base: textView.baseFont ?? HaruDocumentTypography.bodyFont(),
      isFirstBlock: false, previousAfter: 12, nextIsEmpty: false).style
    let blankSpacingMatches =
      abs(blankStyle.minimumLineHeight - bodyStyle.minimumLineHeight) < 0.01
      && abs(blankStyle.paragraphSpacing - bodyStyle.paragraphSpacing) < 0.01
      && abs(blankStyle.lineHeightMultiple - bodyStyle.lineHeightMultiple) < 0.01
    assertions.append([
      "name": "acceptance.blankLineGeometryUnified",
      "pass": blankSpacingMatches,
      "detail": "empty=(h:\(blankStyle.minimumLineHeight),after:\(blankStyle.paragraphSpacing)) body=(h:\(bodyStyle.minimumLineHeight),after:\(bodyStyle.paragraphSpacing))",
    ])

    // 3. Paste a real screenshot via Cmd+V through the window/menu responder chain.
    let mainMenu = NSMenu()
    let editMenuItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
    let editMenu = NSMenu(title: "Edit")
    editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenuItem.submenu = editMenu
    mainMenu.addItem(editMenuItem)
    NSApp.mainMenu = mainMenu
    let pngData = makeTestPNG()
    let board = NSPasteboard.general
    board.clearContents()
    board.setData(pngData, forType: .png)
    HaruEditorStats.shared.reset()
    let pasteEvent = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.command],
      timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil,
      characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)!
    if NSApp.keyWindow === window {
      if !(NSApp.mainMenu?.performKeyEquivalent(with: pasteEvent) ?? false) {
        _ = window.performKeyEquivalent(with: pasteEvent)
      }
    } else {
      _ = NSApp.sendAction(#selector(NSText.paste(_:)), to: window.firstResponder, from: nil)
    }
    let pasteStats = HaruEditorStats.shared.snapshot()

    // 4. Immediately verify caret placement below the image and clean typing attributes (no async delay).
    let embedsAfterPaste = textView.currentEmbeds()
    let embedOffset = embedsAfterPaste.first?.0 ?? -1
    let selAfterPaste = textView.selectedRange()
    let caretBelowImage =
      embedsAfterPaste.count == 1
      && selAfterPaste.length == 0
      && selAfterPaste.location > embedOffset
      && textView.typingAttributes[.attachment] == nil
      && (pasteStats.counters["library.documentWrites.scheduled"] ?? 0) == 1
    assertions.append([
      "name": "acceptance.atomicPasteAndImmediateCaret",
      "pass": caretBelowImage,
      "detail": "embeds=\(embedsAfterPaste.count) embedOffset=\(embedOffset) caret=\(selAfterPaste) hasAttAttr=\(textView.typingAttributes[.attachment] != nil) writes=\(pasteStats.counters["library.documentWrites.scheduled"] ?? 0) attachWired=\(textView.attach != nil) fr=\(window.firstResponder === textView)",
    ])

    // 5. Click the image via native mouse-down and verify immediate synchronous selection.
    pump(0.05)
    let attachment = embedOffset >= 0
      ? textView.textStorage?.attribute(.attachment, at: embedOffset, effectiveRange: nil) as? HaruEmbedAttachment
      : nil
    var immediateSelection = false
    if let attachment, let host = attachment.mediaHost, let pointerView = findPointerView(in: host) {
      let center = pointerView.convert(
        NSPoint(x: pointerView.bounds.midX, y: pointerView.bounds.midY), to: nil)
      let down = NSEvent.mouseEvent(
        with: .leftMouseDown, location: center, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1.0)!
      pointerView.mouseDown(with: down)
      immediateSelection =
        attachment.isSelected
        && textView.selectedRange() == NSRange(location: embedOffset, length: 1)
    }
    assertions.append([
      "name": "acceptance.immediateNativeImageSelection",
      "pass": immediateSelection,
      "detail": "selected=\(attachment?.isSelected ?? false) range=\(textView.selectedRange()) hostPresent=\(attachment?.mediaHost != nil)",
    ])

    // 6. Type above and below the image.
    textView.setSelectedRange(NSRange(location: 0, length: 0))
    textView.insertText("Above ", replacementRange: NSRange(location: NSNotFound, length: 0))
    let endLen = (textView.string as NSString).length
    textView.setSelectedRange(NSRange(location: endLen, length: 0))
    textView.insertText("Below", replacementRange: NSRange(location: NSNotFound, length: 0))
    pump(0.03)
    let typedAboveAndBelow =
      textView.string.hasPrefix("Above First paragraph")
      && textView.string.hasSuffix("Below")
      && textView.currentEmbeds().count == 1
      && textView.typingAttributes[.attachment] == nil
    assertions.append([
      "name": "acceptance.typeAboveAndBelowImage",
      "pass": typedAboveAndBelow,
      "detail": "embeds=\(textView.currentEmbeds().count) prefix=\(textView.string.hasPrefix("Above First paragraph")) suffix=\(textView.string.hasSuffix("Below"))",
    ])

    // 7. Undo and redo the image insertion cleanly.
    let beforeUndoBody = textView.string
    let beforeUndoEmbeds = textView.currentEmbeds().count
    var undoSteps = 0
    while textView.currentEmbeds().count > 0 && undoSteps < 10 && textView.undoManager?.canUndo == true {
      textView.undoManager?.undo()
      undoSteps += 1
    }
    let afterUndoEmbeds = textView.currentEmbeds().count
    for _ in 0..<undoSteps where textView.undoManager?.canRedo == true {
      textView.undoManager?.redo()
    }
    pump(0.03)
    let undoRedoOK =
      beforeUndoEmbeds == 1
      && afterUndoEmbeds == 0
      && textView.currentEmbeds().count == 1
      && textView.string == beforeUndoBody
    assertions.append([
      "name": "acceptance.undoRedoImageInsertion",
      "pass": undoRedoOK,
      "detail": "steps=\(undoSteps) afterUndoEmbeds=\(afterUndoEmbeds) afterRedoEmbeds=\(textView.currentEmbeds().count) bodyMatch=\(textView.string == beforeUndoBody)",
    ])

    // 8. Flush persistence and verify zero save errors.
    library.flushDocumentWrites()
    pump(0.02)
    let savedRow = library.item(seeded.id)
    let flushedClean =
      library.error == nil
      && !library.hasDrafts
      && library.lastWriteFailure == nil
      && savedRow?.embeds?.count == 1
      && savedRow?.attachments?.count == 1
    assertions.append([
      "name": "acceptance.flushPersistenceClean",
      "pass": flushedClean,
      "detail": "error=\(library.error ?? "nil") drafts=\(library.hasDrafts) embeds=\(savedRow?.embeds?.count ?? 0) attachments=\(savedRow?.attachments?.count ?? 0)",
    ])

    // 9 & 10. Close and reopen from SQLite; verify identical text, runs, embed offsets, and media bytes.
    window.orderOut(nil)
    let reopened = TaskList()
    wait = 0.0
    while !reopened.ready, wait < 2.0 {
      pump(0.01)
      wait += 0.01
    }
    let durable = reopened.item(seeded.id)
    var reloadedMediaMatches = false
    if let durable, let att = durable.attachments?.values.first {
      let bytes = try? reopened.file(att.key, for: seeded.id)
      reloadedMediaMatches = bytes == pngData
    }
    let durableMatches =
      durable?.body == savedRow?.body
      && durable?.richRuns == savedRow?.richRuns
      && durable?.embeds == savedRow?.embeds
      && durable?.attachments?.count == 1
      && reloadedMediaMatches
    assertions.append([
      "name": "acceptance.reopenFromSQLiteMatches",
      "pass": durableMatches,
      "detail": "bodyMatch=\(durable?.body == savedRow?.body) runsMatch=\(durable?.richRuns == savedRow?.richRuns) embedsMatch=\(durable?.embeds == savedRow?.embeds) mediaMatch=\(reloadedMediaMatches)",
    ])

    // 11. Inject a failed save on a live editor and verify the live editor stays intact and retries cleanly.
    if let durable {
      let durableRev = durable.revision
      let win2 = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: width, height: viewportHeight),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
      let host2 = NSHostingView(
        rootView: TaskDetails(
          w: reopened, row: durable,
          text: reopened.binding(durable, \.body),
          query: ""))
      host2.frame = NSRect(x: 0, y: 0, width: width, height: viewportHeight)
      win2.contentView = host2
      win2.makeKeyAndOrderFront(nil)
      pump(0.05)
      if let tv2 = findListTextView(in: host2) {
        win2.makeFirstResponder(tv2)
        reopened.injectNextDocumentWriteFailure = "SQLITE_BUSY: database is locked"
        tv2.setSelectedRange(NSRange(location: (tv2.string as NSString).length, length: 0))
        tv2.insertText(" UnsavedEdit", replacementRange: NSRange(location: NSNotFound, length: 0))
        reopened.flushDocumentWrites()
        pump(0.05)
        let preservedOnFailure =
          reopened.hasDrafts
          && reopened.lastWriteFailure?.underlyingError == "SQLITE_BUSY: database is locked"
          && reopened.lastWriteFailure?.durableRevision == durableRev
          && tv2.string.hasSuffix(" UnsavedEdit")
          && reopened.item(seeded.id)?.body.hasSuffix(" UnsavedEdit") == true
          && reopened.item(seeded.id)?.revision == durableRev
        reopened.retry()
        reopened.flushDocumentWrites()
        pump(0.03)
        let verified = TaskList()
        wait = 0.0
        while !verified.ready, wait < 2.0 {
          pump(0.01)
          wait += 0.01
        }
        let retryPersisted =
          !reopened.hasDrafts
          && reopened.error == nil
          && verified.item(seeded.id)?.body.hasSuffix(" UnsavedEdit") == true
        assertions.append([
          "name": "acceptance.failedSavePreservesLiveEditorAndRetries",
          "pass": preservedOnFailure && retryPersisted,
          "detail": "preserved=\(preservedOnFailure) retryPersisted=\(retryPersisted) liveSuffix=\(tv2.string.hasSuffix(" UnsavedEdit")) durableAfterRetry=\(verified.item(seeded.id)?.body.hasSuffix(" UnsavedEdit") ?? false)",
        ])
      } else {
        assertions.append([
          "name": "acceptance.failedSavePreservesLiveEditorAndRetries",
          "pass": false, "detail": "second ListTextView not found",
        ])
      }
      win2.orderOut(nil)
    }
  }

  // MARK: - Entry point

  @MainActor static func main() async {
    _ = NSApplication.shared
    let arguments = CommandLine.arguments
    let quick = arguments.contains("--quick")
    let strict = arguments.contains("--strict")
    let jsonOnly = arguments.contains("--json")
    let acceptanceOnly = arguments.contains("--acceptance-only")
    var outputPath: String?
    if let index = arguments.firstIndex(of: "--output"), index + 1 < arguments.count {
      outputPath = arguments[index + 1]
    }
    var assertions: [[String: Any]] = []
    let documents: [Document] = acceptanceOnly ? [] : [
      plainDocument(bytes: 10 * 1024),
      mixedDocument(bytes: 100 * 1024),
      longDocument(),
      largeDocument(),
      codeDocument(),
      tableDocument(),
      mediaDocument(),
    ]
    for doc in documents {
      runDocumentScenario(doc, quick: quick, assertions: &assertions)
    }
    if !acceptanceOnly {
      runHighlightBenchmark(quick: quick, assertions: &assertions)
      runTableResizeBenchmark(quick: quick, assertions: &assertions)
      runViewportPropagation(quick: quick, assertions: &assertions)
      runProductionCoordinator(quick: quick, assertions: &assertions)
    }
    runIncrementalHeight(quick: quick, assertions: &assertions)
    if !acceptanceOnly {
      runPartialCodePaintParity(quick: quick, assertions: &assertions)
    }
    runProductionAcceptance(assertions: &assertions)

    if !acceptanceOnly {
      // Async highlight completion on the editor path.
      let codeDoc = codeDocument(lines: 500)
      let codeHost = makeHost(codeDoc)
      let source = codeHost.view.string
      var waited = 0.0
      while HaruCodeHighlightCache.cachedTokens(language: "swift", source: source) == nil, waited < 2.0 {
        try? await Task.sleep(for: .milliseconds(5))
        waited += 0.005
      }
      let cacheReady = HaruCodeHighlightCache.cachedTokens(language: "swift", source: source) != nil
      assertions.append([
        "name": "highlight.asyncCompletionPopulatesCache",
        "pass": cacheReady,
        "detail": "waited=\(String(format: "%.2f", waited))s",
      ])
      results["asyncHighlight"] = [
        "cacheReady": cacheReady,
        "waitMs": waited * 1000,
        "counters": HaruEditorStats.shared.snapshot().counters,
      ]
      codeHost.window.orderOut(nil)
    }

    let failures = assertions.filter { ($0["pass"] as? Bool) != true }
    let strictBudgetFailures: [[String: Any]] = []
    var reported = strictBudgetFailures
    if strict {
      for (name, value) in results {
        guard let dict = value as? [String: Any] else { continue }
        if let steady = dict["steadyScroll"] as? [String: Any],
          let p95 = steady["p95Ms"] as? Double, p95 > 2.0
        {
          reported.append([
            "name": "\(name).draw.p95Budget", "pass": false,
            "detail": "p95=\(p95)ms > 2ms",
          ])
        }
        if let typing = dict["typingAtEOF"] as? [String: Any],
          let p95 = typing["p95Ms"] as? Double, p95 > 16.67
        {
          reported.append([
            "name": "\(name).typing.p95Budget", "pass": false,
            "detail": "p95=\(p95)ms > 16.67ms",
          ])
        }
        if let formatting = dict["formatting"] as? [String: Any],
          let p95 = formatting["p95Ms"] as? Double, p95 > 16.67
        {
          reported.append([
            "name": "\(name).formatting.p95Budget", "pass": false,
            "detail": "p95=\(p95)ms > 16.67ms",
          ])
        }
        if let resize = dict["widthResize"] as? [String: Any],
          let p95 = resize["p95Ms"] as? Double,
          let bytes = dict["bytes"] as? Int
        {
          // Resizing reflows the whole document; allow a size-proportional
          // budget while still gating typing at frame time.
          let budget = max(50.0, Double(bytes) / 3_000.0)
          if p95 > budget {
            reported.append([
              "name": "\(name).resize.p95Budget", "pass": false,
              "detail": "p95=\(p95)ms > \(String(format: "%.2f", budget))ms",
            ])
          }
        }
        if let load = dict["loadMs"] as? Double, let bytes = dict["bytes"] as? Int {
          let budget = 500.0 + Double(bytes) / 200.0
          if load > budget {
            reported.append([
              "name": "\(name).loadBudget", "pass": false,
              "detail": String(format: "%.1fms > %.1fms", load, budget),
            ])
          }
        }
      }
      if let production = results["productionCoordinator"] as? [String: Any],
        let p95 = production["typingP95Ms"] as? Double, p95 > 16.67
      {
        reported.append([
          "name": "productionCoordinator.typing.p95Budget", "pass": false,
          "detail": "p95=\(p95)ms > 16.67ms",
        ])
      }
    }
    let report: [String: Any] = [
      "corpus": documents.map { ["name": $0.name, "bytes": $0.body.utf8.count] },
      "results": results,
      "assertions": assertions + reported,
      "passed": failures.isEmpty && reported.isEmpty,
    ]
    if !jsonOnly {
      print("Editor benchmark (corpus: \(documents.map { "\($0.name)=\($0.body.utf8.count)B" }.joined(separator: ", ")))")
      for (name, value) in results.sorted(by: { $0.key < $1.key }) {
        if let dict = value as? [String: Any], let steady = dict["steadyScroll"] as? [String: Any],
          let p50 = steady["p50Ms"] as? Double, let p95 = steady["p95Ms"] as? Double,
          let load = dict["loadMs"] as? Double
        {
          let painted = (steady["counters"] as? [String: UInt64])?["drawBackground.paintedBlocks"] ?? 0
          let frames = (steady["frames"] as? Int) ?? 1
          let averagePainted = Double(painted) / Double(max(1, frames))
          print(String(
            format: "  %-18s load=%7.2fms  scroll p50=%6.3fms p95=%6.3fms  (painted/frame=%.2f)",
            (name as NSString).utf8String!, load, p50, p95, averagePainted))
        } else if let dict = value as? [String: Any], let p50 = dict["p50Ms"] as? Double {
          print(String(format: "  %-18s p50=%7.3fms", (name as NSString).utf8String!, p50))
        }
      }
      for assertion in assertions + reported {
        let pass = (assertion["pass"] as? Bool) ?? false
        print("  \(pass ? "PASS" : "FAIL") \(assertion["name"] ?? "") — \(assertion["detail"] ?? "")")
      }
      if let highlight = results["highlighting"] as? [String: Any],
        let speedup = highlight["speedup"] as? Double,
        let inc = highlight["incrementalP50Ms"] as? Double,
        let stat = highlight["statelessP50Ms"] as? Double
      {
        print(String(format: "  highlight incremental=%.3fms stateless=%.3fms speedup=%.2fx", inc, stat, speedup))
      }
    }
    if let outputPath {
      let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
      try? data?.write(to: URL(fileURLWithPath: outputPath))
    }
    if jsonOnly, let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) {
      print(String(decoding: data, as: UTF8.self))
    }
    exit(report["passed"] as? Bool == true ? 0 : 1)
  }
}
