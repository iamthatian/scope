import AppKit
import AVKit
import PDFKit
import WebKit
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
      let paragraph = "Paragraph \(section) describes important details with emphasis, inline code, underline and a link to https://example.org/\(section) while mixing 한글 and 🌱 text.\n"
      let start = builder.offset
      builder.add(paragraph)
      builder.mark("bold", needle: "important", in: paragraph, start: start)
      builder.mark("italic", needle: "emphasis", in: paragraph, start: start)
      builder.mark("code", needle: "code", in: paragraph, start: start)
      builder.mark("underline", needle: "underline", in: paragraph, start: start)
      builder.add("• Bullet \(section) with a short actionable item\n")
      builder.add("Numbered \(section) detail line with a little more text to wrap if needed.\n")
      builder.add("Quoted observation \(section) remains calm and readable.\n", kind: "quote", value: "1")
      builder.add("Callout note \(section) keeps its card treatment.\n", kind: "quote", value: "NOTE")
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
    var verifySaved: (() -> Bool)? = nil
    var diagnostics: (() -> String)? = nil

    @MainActor func resize(to width: CGFloat, includingWindow: Bool = false) {
      let size = NSSize(width: width, height: EditorBenchmark.viewportHeight)
      // WindowServer can throttle synchronous window resizing. Measure it
      // separately in the visible display-link run.
      if includingWindow { window.setContentSize(size) }
      else { scroll.setFrameSize(size) }
      scroll.layoutSubtreeIfNeeded()
      let target = scroll.contentSize.width
      let measured = (view.textContainer?.size.width ?? 0) + 2 * view.textContainerInset.width
      precondition(abs(scroll.bounds.width - width) < 1 && abs(view.bounds.width - target) < 1
        && abs(measured - target) < 1,
        "Window \(width), scroll \(scroll.bounds.width), clip \(target), view \(view.bounds.width), text \(measured)")
    }
  }

  static func makeHost(_ doc: Document, contentAlreadyFormatted: Bool = false) -> Host {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: viewportHeight),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: viewportHeight))
    scroll.hasVerticalScroller = true
    scroll.drawsBackground = false
    let view = NativeTextSystem.makeEditor()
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
      if view.usesViewportSizing {
        _ = view.viewportHeight(for: width)
      } else {
        layout.ensureLayout(for: layout.documentRange)
      }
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

  static func renderSlice(_ view: ListTextView, rect: NSRect, capture: ((Data) -> Void)? = nil) -> Double {
    let scale: CGFloat = 2
    let w = max(1, Int(ceil(rect.width * scale)))
    let h = max(1, Int(ceil(rect.height * scale)))
    guard
      let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)
    else { return 0 }
    if capture != nil { rep.bitmapData?.initialize(repeating: 0, count: rep.bytesPerRow * h) }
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
    let elapsed = Double(nowNanos() - start) / 1_000_000
    if let capture, let bytes = rep.bitmapData {
      capture(Data(bytes: bytes, count: rep.bytesPerRow * h))
    }
    return elapsed
  }

  static func checkWrappedCodeDrawing(assertions: inout [[String: Any]]) {
    var builder = Builder()
    for _ in 0..<36 {
      builder.add("A wrapping paragraph with 한글 and 🌱, followed by ")
      builder.add("x + y", kind: "code")
      builder.add(" and more prose, then ")
      builder.add("longer inline code that can wrap across several visual lines", kind: "code")
      builder.add(".\n")
    }
    let host = makeHost(Document(name: "wrapped-code", body: builder.text, runs: builder.runs, embeds: []))
    defer { host.window.orderOut(nil) }
    var failures = 0
    for (index, column) in [CGFloat(380), 380, 560, 380].enumerated() {
      host.resize(to: column)
      if index == 3 {
        host.view.insertText("new text ", replacementRange: NSRange(location: 0, length: 0))
      }
      let clip = host.scroll.contentView
      clip.scroll(to: NSPoint(x: 0, y: index == 1 ? 52 : 0))
      host.scroll.reflectScrolledClipView(clip)
      host.scroll.layoutSubtreeIfNeeded()
      let rect = host.view.visibleRect
      _ = renderSlice(host.view, rect: rect)
      var cached = Data(), fresh = Data()
      _ = renderSlice(host.view, rect: rect) { cached = $0 }
      host.view.clearPillGeometryForBenchmark()
      _ = renderSlice(host.view, rect: rect) { fresh = $0 }
      if cached.isEmpty || cached != fresh { failures += 1 }
    }
    assertions.append(["name": "draw.wrappedCodeMatchesFreshLayout", "pass": failures == 0,
      "detail": "4 cases, failures=\(failures)"])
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

  static func runTransactions(assertions: inout [[String: Any]]) {
    let original = "한🌱 /eq"
    let host = makeHost(Document(name: "transactions", body: original, runs: [], embeds: []))
    let view = host.view
    let coordinator = WritingView.Coordinator(Binding(get: { "" }, set: { _ in }))
    var publications: [String] = []
    coordinator.documentChanged = { publications.append($0.body) }
    view.delegate = coordinator
    defer { host.window.orderOut(nil); withExtendedLifetime(coordinator) {} }
    let initial = NSRange(location: original.utf16.count, length: 0)
    view.setSelectedRange(initial)
    let start = view.documentRevision
    func check(_ label: String, _ valid: Bool, _ count: Int) {
      assertions.append([
        "name": "transaction.\(label)",
        "pass": valid && publications.count == count && view.documentRevision == start + UInt64(count)
          && publications.last == view.string && view.lastTransaction?.after == view.selectedRange()
          && view.currentSemanticRuns() == RichDocument.runs(in: view.textStorage!),
        "detail": "publications=\(publications.count) generations=\(view.documentRevision - start) selection=\(view.selectedRange())",
      ])
    }
    view.executeSlashCommand("formula", replacing: (original as NSString).range(of: "/eq"))
    let formula = view.string
    let selected = view.selectedRange()
    check("slash", formula == "한🌱 \u{fffc}" && selected.length == 1
      && view.currentSemanticRuns().contains { $0.kind == "math" }
      && view.lastTransaction?.before == initial && view.lastTransaction?.owner == .command, 1)
    view.undoManager?.undo()
    check("undo", view.string == original && view.selectedRange() == initial && view.lastTransaction?.owner == .undo, 2)
    view.undoManager?.redo()
    check("redo", view.string == formula && view.selectedRange() == selected && view.lastTransaction?.owner == .redo, 3)
    view.setSelectedRange(NSRange(location: 0, length: 1))
    view.applyStyle(WritingAction.inline[0])
    check("mark", view.currentSemanticRuns().contains { $0.kind == "bold" }, 4)
    view.undoManager?.undo()
    check("undoMark", !view.currentSemanticRuns().contains { $0.kind == "bold" }, 5)
    view.setSelectedRange(NSRange(location: 0, length: 0))
    view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
    check("typing", view.string == "x" + formula && view.lastTransaction?.owner == .native, 6)
    coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
    view.refreshFormatting()
    check("noEcho", true, 6)
    view.breakUndoCoalescing()
    pump(0.01)
    view.setSelectedRange(NSRange(location: 2, length: 2))
    let replaced = view.replaceSearchMatch(NSRange(location: 0, length: 1), with: "long")
    check("mappedSelection", replaced && view.selectedRange() == NSRange(location: 5, length: 2), 7)
    let stale = view.replaceAllSearchMatches([NSRange(location: 0, length: 1)], with: "", expectedRevision: start)
    check("stale", !stale, 7)
    pump(0.01)
    let all = view.replaceAllSearchMatches([NSRange(location: 0, length: 1), NSRange(location: 2, length: 1)],
      with: "xx", expectedRevision: view.documentRevision)
    check("replaceAll", all && view.selectedRange() == NSRange(location: 7, length: 2), 8)
    view.undoManager?.undo()
    check("undoAll", view.string == "long" + formula, 9)
    view.undoManager?.redo()
    check("redoAll", view.string == "xxoxxg" + formula, 10)
    view.setSelectedRange(NSRange(location: 0, length: 0))
    view.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    let heldComposition = publications.count == 10
    view.insertText("한", replacementRange: NSRange(location: NSNotFound, length: 0))
    check("composition", heldComposition && view.string.hasPrefix("한xx"), 11)
    view.breakUndoCoalescing()
    pump(0.01)
    let beforeMarks = view.currentSemanticRuns()
    view.editorHistory.beginExplicitGroup()
    for index in [1, 3] {
      view.setSelectedRange(NSRange(location: index, length: 1))
      view.applyStyle(WritingAction.inline[0])
    }
    view.editorHistory.endExplicitGroup()
    let afterMarks = view.currentSemanticRuns()
    view.undoManager?.undo()
    check("groupedMarksUndo", beforeMarks != afterMarks && view.currentSemanticRuns() == beforeMarks, 14)
    view.undoManager?.redo()
    check("groupedMarksRedo", view.currentSemanticRuns() == afterMarks, 15)

    // A formatting command and native typing can share one AppKit undo
    // group. The untouched paragraphs between them must not be repainted.
    let body = String(repeating: "Paragraph 한글 🌱\n", count: 500)
    let mixed = makeHost(Document(name: "mixed-undo", body: body, runs: [], embeds: []))
    defer { mixed.window.orderOut(nil) }
    let editor = mixed.view
    editor.editorHistory.beginExplicitGroup()
    editor.setSelectedRange(NSRange(location: body.utf16.count, length: 0))
    editor.insertText("끝", replacementRange: NSRange(location: NSNotFound, length: 0))
    editor.setSelectedRange(NSRange(location: 0, length: 4))
    editor.applyStyle(WritingAction.inline[0])
    editor.editorHistory.endExplicitGroup()
    let marked = editor.currentSemanticRuns()
    HaruEditorStats.shared.reset()
    editor.undoManager?.undo()
    let restored = HaruBlockSentinel.logicalString(of: editor.textStorage!) == body && editor.currentSemanticRuns().isEmpty
    editor.undoManager?.redo()
    let repainted = HaruEditorStats.shared.snapshot().counters["Formatting.paint.characters"] ?? 0
    assertions.append(["name": "mixedUndo.localPaint",
      "pass": restored && !marked.isEmpty && HaruBlockSentinel.logicalString(of: editor.textStorage!) == body + "끝"
        && editor.currentSemanticRuns() == marked && repainted < 500,
      "detail": "repainted=\(repainted), restored=\(restored)"])
  }

  @MainActor
  static func makeHistoryHost(_ body: String, runs: [RichRun]? = nil, embeds: [DocumentEmbed] = []) -> (Host, WritingView.Coordinator) {
    let host = makeHost(Document(name: "history", body: body, runs: runs, embeds: embeds))
    let coordinator = WritingView.Coordinator(Binding(get: { "" }, set: { _ in }))
    host.view.delegate = coordinator
    return (host, coordinator)
  }

  /// Acceptance + property checks for the shared semantic history model.
  static func runHistoryAcceptance(assertions: inout [[String: Any]]) {
    var checks: [[String: Any]] = []
    func report(_ name: String, _ pass: Bool, _ detail: String = "") {
      checks.append(["name": "history.\(name)", "pass": pass, "detail": detail])
    }

    // 1. Native typing grouping, pause, locality, selection boundary.
    do {
      let body = "First paragraph\nSecond paragraph\nThird paragraph\n"
      let (host, coordinator) = makeHistoryHost(body)
      var publications: [String] = []
      coordinator.documentChanged = { publications.append($0.body) }
      let view = host.view
      defer { host.window.orderOut(nil); withExtendedLifetime(coordinator) {} }
      var now = ContinuousClock.now
      view.editorHistory.clockNow = { now }

      view.setSelectedRange(NSRange(location: 15, length: 0))
      for ch in "abc" {
        view.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: 0))
        now = now.advanced(by: .milliseconds(60))
      }
      let continuous = view.editorHistory.undoDepth == 1 && view.string.hasPrefix("First paragraphabc")
      report("typing.continuousGroups", continuous, "depth=\(view.editorHistory.undoDepth)")

      now = now.advanced(by: .milliseconds(650))
      view.insertText("d", replacementRange: NSRange(location: NSNotFound, length: 0))
      report("typing.pauseCreatesSeparateEvent", view.editorHistory.undoDepth == 2, "depth=\(view.editorHistory.undoDepth)")

      let depthBeforeMove = view.editorHistory.undoDepth
      let p2 = (view.string as NSString).range(of: "Second").location
      view.setSelectedRange(NSRange(location: p2, length: 0))
      let moveCreatedEvent = view.editorHistory.undoDepth != depthBeforeMove
      view.insertText("z", replacementRange: NSRange(location: NSNotFound, length: 0))
      report("typing.otherParagraphIsolated", !moveCreatedEvent && view.editorHistory.undoDepth == 3,
        "depth=\(view.editorHistory.undoDepth) moveEvent=\(moveCreatedEvent)")

      // One undo removes the isolated paragraph edit, leaving the first edit intact.
      publications.removeAll()
      view.undoManager?.undo()
      let firstEditIntact = view.string.hasPrefix("First paragraphabcd")
        && !view.string.contains("zSecond")
      report("typing.undoRestoresLocalContext", firstEditIntact && publications.count == 1,
        "publications=\(publications.count)")

      // Repeated Backspace coalesces and restores contiguous deleted text.
      let (delHost, delCoord) = makeHistoryHost("Delete me")
      let del = delHost.view
      defer { delHost.window.orderOut(nil); withExtendedLifetime(delCoord) {} }
      var delNow = ContinuousClock.now
      del.editorHistory.clockNow = { delNow }
      del.setSelectedRange(NSRange(location: 9, length: 0))
      for _ in 0..<3 {
        del.deleteBackward(nil)
        delNow = delNow.advanced(by: .milliseconds(40))
      }
      let backspaceGrouped = del.editorHistory.undoDepth == 1 && del.string == "Delete"
      del.undoManager?.undo()
      report("typing.repeatedBackspaceCoalesces", backspaceGrouped && del.string == "Delete me",
        "depth=\(del.editorHistory.undoDepth) text=\(del.string)")

      // Repeated forward Delete coalesces and restores the deleted text.
      let (fHost, fCoord) = makeHistoryHost("Forward delete")
      let fwd = fHost.view
      defer { fHost.window.orderOut(nil); withExtendedLifetime(fCoord) {} }
      fwd.setSelectedRange(NSRange(location: 0, length: 0))
      for _ in 0..<3 { fwd.deleteForward(nil) }
      let forwardGrouped = fwd.editorHistory.undoDepth == 1 && fwd.string == "ward delete"
      fwd.undoManager?.undo()
      report("typing.repeatedForwardDeleteCoalesces", forwardGrouped && fwd.string == "Forward delete",
        "depth=\(fwd.editorHistory.undoDepth) text=\(fwd.string)")
    }

    // 2. Paste isolation, formatting selection context, collapsed caret.
    do {
      let (host, coordinator) = makeHistoryHost("Hello")
      let view = host.view
      defer { host.window.orderOut(nil); withExtendedLifetime(coordinator) {} }
      view.setSelectedRange(NSRange(location: 5, length: 0))
      let clipboard = Formatting.clipboardItem(NSAttributedString(string: " world"))
      guard let fragment = Formatting.readNativeFragment(clipboard) else {
        report("paste.isolated", false, "clipboard decode failed")
        return
      }
      view.pasteNativeFragment(fragment)
      view.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
      let isolated = view.editorHistory.undoDepth == 2 && view.string == "Hello world!"
      view.undoManager?.undo()
      let undoOnlyTyping = view.string == "Hello world"
      view.undoManager?.undo()
      let undoPaste = view.string == "Hello"
      report("paste.isolated", isolated && undoOnlyTyping && undoPaste,
        "depth=\(view.editorHistory.undoDepth) text=\(view.string)")

      // Formatting preserves the original text selection and redo restores the
      // post-edit selection, not the selection present at undo time.
      let sentence = "This is important information for tomorrow."
      let (fmtHost, fmtCoord) = makeHistoryHost(sentence)
      let fmt = fmtHost.view
      defer { fmtHost.window.orderOut(nil); withExtendedLifetime(fmtCoord) {} }
      let word = (sentence as NSString).range(of: "important")
      fmt.setSelectedRange(word)
      fmt.applyStyle(WritingAction.inline[0])
      let bolded = fmt.currentSemanticRuns().contains { $0.kind == "bold" }
      fmt.undoManager?.undo()
      let restoredSelection = fmt.selectedRange() == word && fmt.string == sentence
        && fmt.currentSemanticRuns().isEmpty
      fmt.setSelectedRange(NSRange(location: 0, length: 0))
      fmt.undoManager?.redo()
      let redoSelection = fmt.selectedRange() == word
        && fmt.currentSemanticRuns().contains { $0.kind == "bold" }
      report("formatting.selectionContext", bolded && restoredSelection && redoSelection,
        "selection=\(fmt.selectedRange()) expected=\(word)")

      let depth = fmt.editorHistory.undoDepth
      fmt.setSelectedRange(NSRange(location: 0, length: 0))
      fmt.applyStyle(WritingAction.inline[0])
      report("formatting.collapsedCaretCreatesNoEvent", fmt.editorHistory.undoDepth == depth,
        "depth=\(fmt.editorHistory.undoDepth)")
    }

    // 3. Slash commands and markdown input rules restore literal triggers.
    do {
      let (host, coordinator) = makeHistoryHost(" /table")
      let view = host.view
      defer { host.window.orderOut(nil); withExtendedLifetime(coordinator) {} }
      let trigger = (view.string as NSString).range(of: "/table")
      var publications: [String] = []
      coordinator.documentChanged = { publications.append($0.body) }
      view.executeSlashCommand("formula", replacing: trigger)
      let converted = view.string.contains("\u{fffc}")
      view.undoManager?.undo()
      let restored = view.string == " /table"
      view.undoManager?.redo()
      report("slash.restoresLiteralTrigger", converted && restored && view.string.contains("\u{fffc}"),
        "text=\(view.string) pubs=\(publications.count)")

      let (styleHost, styleCoord) = makeHistoryHost(" /table")
      let styled = styleHost.view
      defer { styleHost.window.orderOut(nil); withExtendedLifetime(styleCoord) {} }
      if let tableAction = (WritingAction.all + WritingAction.blocks).first(where: { $0.command == "table" }) {
        let range = (styled.string as NSString).range(of: "/table")
        styled.executeSlashStyle(tableAction, replacing: range)
        let inserted = styled.string.contains("\u{fffc}")
        styled.undoManager?.undo()
        report("slash.tableRestoresTrigger", inserted && styled.string == " /table",
          "text=\(styled.string)")
      }

      let (ruleHost, ruleCoord) = makeHistoryHost("")
      let rule = ruleHost.view
      defer { ruleHost.window.orderOut(nil); withExtendedLifetime(ruleCoord) {} }
      rule.setSelectedRange(NSRange(location: 0, length: 0))
      rule.insertText("-", replacementRange: NSRange(location: NSNotFound, length: 0))
      rule.insertText(" ", replacementRange: NSRange(location: NSNotFound, length: 0))
      let convertedBullet = rule.string == "• "
      let depthAfterRule = rule.editorHistory.undoDepth
      rule.undoManager?.undo()
      let restoredLiteral = rule.string == "-"
      let noRetrigger = rule.editorHistory.undoDepth == depthAfterRule - 1
      rule.undoManager?.redo()
      let redidConversion = rule.string == "• "
      report("inputRule.reversibleWithoutRetrigger",
        convertedBullet && restoredLiteral && noRetrigger && redidConversion,
        "afterUndo=\(rule.string.debugDescription) afterRedo=\(rule.string.debugDescription) depth=\(rule.editorHistory.undoDepth)")
    }

    // 4. Structural moves are atomic; publication is exactly once per undo/redo.
    do {
      let (host, coordinator) = makeHistoryHost("Alpha\nBeta\nGamma\n")
      let view = host.view
      defer { host.window.orderOut(nil); withExtendedLifetime(coordinator) {} }
      var publications = 0
      coordinator.documentChanged = { _ in publications += 1 }
      let source = NSRange(location: 0, length: 6) // "Alpha\n"
      view.moveEmbeddedRange(source, to: 11)        // after "Beta\n"
      func logical() -> String {
        HaruBlockSentinel.logicalString(of: view.textStorage!)
      }
      let moved = logical() == "Beta\nAlpha\nGamma\n" && view.editorHistory.undoDepth == 1
      publications = 0
      view.undoManager?.undo()
      let undoAtomic = logical() == "Alpha\nBeta\nGamma\n" && publications == 1
      publications = 0
      view.undoManager?.redo()
      let redoAtomic = logical() == "Beta\nAlpha\nGamma\n" && publications == 1
      report("structural.blockMoveAtomic", moved && undoAtomic && redoAtomic,
        "depth=\(view.editorHistory.undoDepth) pubs=\(publications) text=\(logical().debugDescription)")
    }

    // 5. Table edits store semantic identity + payload and survive reconstruction.
    do {
      let table = HaruTableBlock.empty(columns: 2, bodyRows: 1)
      let payload = table.attributedPayload()
      let doc = Document(name: "table-history", body: payload.string,
        runs: RichDocument.runs(in: payload), embeds: [])
      let host = makeHost(doc)
      let coordinator = WritingView.Coordinator(Binding(get: { "" }, set: { _ in }))
      host.view.delegate = coordinator
      let view = host.view
      defer { host.window.orderOut(nil); withExtendedLifetime(coordinator) {} }
      let document = EditorSession.DocumentState()
      document.recordProjection(body: doc.body, blocks: SemanticBlocks(body: doc.body,
        runs: doc.runs ?? [], embeds: [], previous: nil, edit: nil))
      view.projection.bind(to: document, record: UUID())
      view.syncTables()
      let storage = view.textStorage!
      let ns = (storage.string as NSString).range(of: "\u{fffc}")
      let attachment = ns.location != NSNotFound
        ? storage.attribute(.attachment, at: ns.location, effectiveRange: nil) as? HaruTableAttachment
        : nil
      if let attachment {
        let updated = attachment.table.updatingCell(row: 1, col: 0, markdown: "Changed")
        attachment.onCommit?(updated)
        let committed = attachment.table.cell(row: 1, col: 0).text == "Changed"
          && view.editorHistory.undoDepth == 1
        // Reconstruct the attachment at the same offset (new instance, new tableID).
        storage.removeAttribute(.attachment, range: NSRange(location: ns.location, length: 1))
        view.syncTables()
        let rebuilt = storage.attribute(.attachment, at: ns.location, effectiveRange: nil) as? HaruTableAttachment
        view.undoManager?.undo()
        let afterUndo = (storage.attribute(.attachment, at: ns.location, effectiveRange: nil) as? HaruTableAttachment)?.table
          .cell(row: 1, col: 0).text == table.cell(row: 1, col: 0).text
        view.undoManager?.redo()
        let afterRedo = (storage.attribute(.attachment, at: ns.location, effectiveRange: nil) as? HaruTableAttachment)?.table
          .cell(row: 1, col: 0).text == "Changed"
        report("table.editSurvivesReconstruction",
          committed && rebuilt != nil && rebuilt !== attachment && afterUndo && afterRedo,
          "committed=\(committed) rebuilt=\(rebuilt != nil) undo=\(afterUndo) redo=\(afterRedo)")
      } else {
        report("table.editSurvivesReconstruction", false, "missing table attachment")
      }
    }

    // 6. Image attachment: insert/delete restore identity; resize is one event.
    do {
      let (host, coordinator) = makeHistoryHost("Before\nAfter\n")
      let view = host.view
      defer { host.window.orderOut(nil); withExtendedLifetime(coordinator) {} }
      let embed = HaruEmbedAttachment(embedID: "img-history-1", title: "Photo.png", kindRaw: "image")
      view.setSelectedRange(NSRange(location: 7, length: 0))
      view.insertEmbed(embed)
      let inserted = view.currentEmbeds().contains { $0.1 == "img-history-1" }
        && view.editorHistory.undoDepth == 1

      // Resize gesture completion creates exactly one isolated event.
      let depthBeforeResize = view.editorHistory.undoDepth
      embed.onResizeBegin?()
      embed.displayFraction = 0.5
      embed.onResize?(0.5)
      let oneResizeEvent = view.editorHistory.undoDepth == depthBeforeResize + 1
      view.undoManager?.undo()
      let resizeUndone = abs(embed.displayFraction - 1.0) < 0.001
      view.undoManager?.redo()
      let resizeRedone = abs(embed.displayFraction - 0.5) < 0.001
      report("attachment.resizeSingleEvent", inserted && oneResizeEvent && resizeUndone && resizeRedone,
        "depth=\(view.editorHistory.undoDepth) fraction=\(embed.displayFraction)")

      // Delete image, undo restores the asset reference.
      if let offset = view.currentEmbeds().first(where: { $0.1 == "img-history-1" })?.0 {
        let depthBeforeDelete = view.editorHistory.undoDepth
        let identity = view.textStorage?.attribute(.attachment, at: offset, effectiveRange: nil) as AnyObject?
        view.setSelectedRange(NSRange(location: offset, length: 1))
        view.deleteBackward(nil)
        let deleted = view.currentEmbeds().isEmpty && view.editorHistory.undoDepth == depthBeforeDelete + 1
        view.undoManager?.undo()
        let restored = view.currentEmbeds().contains { $0.1 == "img-history-1" }
        let sameObject = view.textStorage?.attribute(.attachment, at: offset, effectiveRange: nil) as AnyObject? === identity
        report("attachment.deleteRestoresAsset", deleted && restored && sameObject,
          "deleted=\(deleted) restored=\(restored) sameObject=\(sameObject)")
      } else {
        report("attachment.deleteRestoresAsset", false, "embed offset missing")
      }

      // A text edit elsewhere never recreates or dirties the image attachment.
      if let offset = view.currentEmbeds().first(where: { $0.1 == "img-history-1" })?.0 {
        let before = view.textStorage?.attribute(.attachment, at: offset, effectiveRange: nil) as AnyObject?
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.insertText("X", replacementRange: NSRange(location: NSNotFound, length: 0))
        view.undoManager?.undo()
        let after = view.textStorage?.attribute(.attachment, at: offset, effectiveRange: nil) as AnyObject?
        report("attachment.textUndoKeepsAttachment", before === after && view.currentEmbeds().count == 1,
          "sameObject=\(before === after)")
      }
    }

    // 7. IME composition (Korean, Japanese, Chinese), emoji and combining text.
    func compositionCase(_ name: String, initial: String, marked: [String], committed: String) -> (Bool, String) {
      let (host, coordinator) = makeHistoryHost(initial)
      let view = host.view
      defer { host.window.orderOut(nil); withExtendedLifetime(coordinator) {} }
      var publications = 0
      coordinator.documentChanged = { _ in publications += 1 }
      let start = (initial as NSString).length
      view.setSelectedRange(NSRange(location: start, length: 0))
      for value in marked {
        view.setMarkedText(value, selectedRange: NSRange(location: value.utf16.count, length: 0),
          replacementRange: NSRange(location: NSNotFound, length: 0))
      }
      let intermediateDepth = view.editorHistory.undoDepth
      view.insertText(committed, replacementRange: NSRange(location: NSNotFound, length: 0))
      view.unmarkText()
      let committedText = view.string == initial + committed
      let oneEvent = view.editorHistory.undoDepth == 1 && intermediateDepth == 0
      view.undoManager?.undo()
      let undone = view.string == initial
      view.undoManager?.redo()
      let redone = view.string == initial + committed
      return (committedText && oneEvent && undone && redone,
        "text=\(view.string) depth=\(view.editorHistory.undoDepth) pubs=\(publications)")
    }
    let korean = compositionCase("korean", initial: "Start ", marked: ["ㅎ", "하"], committed: "한")
    report("ime.koreanComposition", korean.0, korean.1)
    let japanese = compositionCase("japanese", initial: "Start ", marked: ["に", "にほ"], committed: "日本")
    report("ime.japaneseComposition", japanese.0, japanese.1)
    let chinese = compositionCase("chinese", initial: "Start ", marked: ["ni", "nih"], committed: "你好")
    report("ime.chineseComposition", chinese.0, chinese.1)

    do {
      let (host, coordinator) = makeHistoryHost("Unicode ")
      let view = host.view
      defer { host.window.orderOut(nil); withExtendedLifetime(coordinator) {} }
      view.setSelectedRange(NSRange(location: 8, length: 0))
      view.insertText("🌱", replacementRange: NSRange(location: NSNotFound, length: 0))
      view.insertText("e\u{301}", replacementRange: NSRange(location: NSNotFound, length: 0))
      view.insertText("👨‍👩‍👧‍👦", replacementRange: NSRange(location: NSNotFound, length: 0))
      let typed = view.string == "Unicode 🌱e\u{301}👨‍👩‍👧‍👦"
      while view.editorHistory.canUndo { view.undoManager?.undo() }
      let restored = view.string == "Unicode "
      while view.editorHistory.canRedo { view.undoManager?.redo() }
      report("unicode.emojiAndCombiningRoundTrip",
        typed && restored && view.string == "Unicode 🌱e\u{301}👨‍👩‍👧‍👦",
        "text=\(view.string) depth=\(view.editorHistory.undoDepth)")
    }

    // 8. Caret stability + single publication per undo/redo.
    do {
      let (host, coordinator) = makeHistoryHost("Caret stability")
      let view = host.view
      defer { host.window.orderOut(nil); withExtendedLifetime(coordinator) {} }
      var publications = 0
      coordinator.documentChanged = { _ in publications += 1 }
      var logicalJumps = 0
      view.caretJumpObserver = { event in
        if event.kind == .logicalSelection { logicalJumps += 1 }
      }
      view.setSelectedRange(NSRange(location: 4, length: 0))
      view.insertText("abc", replacementRange: NSRange(location: NSNotFound, length: 0))
      let afterTyping = view.selectedRange()
      publications = 0
      logicalJumps = 0
      view.undoManager?.undo()
      let undoOnce = publications == 1 && logicalJumps == 0
      let undoSelection = view.selectedRange()
      publications = 0
      view.undoManager?.redo()
      let redoOnce = publications == 1 && logicalJumps == 0
      report("caret.singlePublicationNoJumps",
        undoOnce && redoOnce && undoSelection == NSRange(location: 4, length: 0)
          && view.selectedRange() == afterTyping,
        "undoPubs=\(publications) jumps=\(logicalJumps) sel=\(view.selectedRange())")
    }

    // 9. Remote/external edits, document switching, acknowledgements, metadata.
    do {
      let (host, coordinator) = makeHistoryHost("Hello")
      let view = host.view
      defer { host.window.orderOut(nil); withExtendedLifetime(coordinator) {} }
      view.setSelectedRange(NSRange(location: 5, length: 0))
      view.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
      let depth = view.editorHistory.undoDepth

      // Persistence acknowledgement / echo must not clear history.
      let echoEmbeds = view.currentEmbeds().map { DocumentEmbed(offset: $0.0, id: $0.1) }
      _ = view.loadRich(view.string, runs: view.currentSemanticRuns(), embeds: echoEmbeds)
      view.notePublishedDocument(body: view.string, runs: view.currentSemanticRuns())
      let echoKeptHistory = view.editorHistory.undoDepth == depth

      // External insert at the start maps the local edit's stored range.
      let storage = view.textStorage!
      storage.beginEditing()
      storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: ">>")
      storage.endEditing()
      view.editorHistory.mapThroughExternalEdit(
        EditorPositionMap(removed: NSRange(location: 0, length: 0), insertedLength: 2))
      view.setSelectedRange(NSRange(location: 7, length: 0))
      view.performSemanticUndo()
      let mappedUndo = view.string == ">>Hello" && view.editorHistory.undoDepth == 0
      report("replication.externalEditPreservesMappedHistory", echoKeptHistory && mappedUndo,
        "text=\(view.string) depth=\(view.editorHistory.undoDepth)")

      // A real external document update (e.g. remote sync) maps local history.
      let (extHost, extCoord) = makeHistoryHost("Hello")
      let ext = extHost.view
      defer { extHost.window.orderOut(nil); withExtendedLifetime(extCoord) {} }
      ext.setSelectedRange(NSRange(location: 5, length: 0))
      ext.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
      let extDepth = ext.editorHistory.undoDepth
      let extAccepted = ext.loadRich("Hello! remote", runs: [], embeds: [])
      let extKept = ext.editorHistory.undoDepth == extDepth
        && ext.editorHistory.canUndo && ext.string == "Hello! remote"
      ext.undoManager?.undo()
      let extUndidLocal = ext.string == "Hello remote"
      ext.undoManager?.redo()
      let extRedidLocal = ext.string == "Hello! remote"
      report("replication.externalUpdateMapsLocalHistory",
        extAccepted && extKept && extUndidLocal && extRedidLocal,
        "accepted=\(extAccepted) kept=\(extKept) undo=\(extUndidLocal) redo=\(extRedidLocal) depth=\(ext.editorHistory.undoDepth)")

      // Local edit after undo invalidates redo.
      let (invHost, invCoord) = makeHistoryHost("Base")
      let inv = invHost.view
      defer { invHost.window.orderOut(nil); withExtendedLifetime(invCoord) {} }
      inv.setSelectedRange(NSRange(location: 4, length: 0))
      inv.insertText("A", replacementRange: NSRange(location: NSNotFound, length: 0))
      inv.undoManager?.undo()
      let hadRedo = inv.editorHistory.canRedo
      inv.insertText("B", replacementRange: NSRange(location: NSNotFound, length: 0))
      let oldRedoCleared = !inv.editorHistory.canRedo
      inv.undoManager?.undo()
      let afterUndo = inv.string == "Base"
      report("replication.localEditInvalidatesRedo", hadRedo && oldRedoCleared && afterUndo,
        "text=\(inv.string) redo=\(inv.editorHistory.canRedo)")

      // Excluded metadata never enters editor history.
      let metadataRecorded = view.editorHistory.record(
        origin: .system, intent: .external, policy: .exclude,
        operation: .replaceText(TextReplacementOp(
          range: NSRange(location: 0, length: 0), removed: NSAttributedString(),
          inserted: NSAttributedString(string: "meta"))),
        selectionBefore: SelectionBookmark(range: NSRange(location: 0, length: 0)),
        selectionAfter: SelectionBookmark(range: NSRange(location: 0, length: 0)))
      report("boundaries.metadataExcludedFromHistory", !metadataRecorded,
        "recorded=\(metadataRecorded)")

      // Switching documents clears history and never replays the old document.
      let (switchHost, switchCoord) = makeHistoryHost("Doc one")
      let switching = switchHost.view
      defer { switchHost.window.orderOut(nil); withExtendedLifetime(switchCoord) {} }
      switching.setSelectedRange(NSRange(location: 7, length: 0))
      switching.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
      let hadEvents = switching.editorHistory.canUndo
      switching.resetDocumentRevisionTracking(documentID: UUID())
      let clearedOnSwitch = !switching.editorHistory.canUndo && !switching.editorHistory.canRedo
      let replayed = switching.performSemanticUndo()
      report("boundaries.documentSwitchNeverReplaysOldEdits", hadEvents && clearedOnSwitch && !replayed,
        "hadEvents=\(hadEvents) cleared=\(clearedOnSwitch) replayed=\(replayed)")
    }

    // 10. Property test: random valid transactions, undo all → initial, redo all → final.
    do {
      let initial = "Alpha paragraph\nBeta paragraph\n"
      let (host, coordinator) = makeHistoryHost(initial)
      let view = host.view
      defer { host.window.orderOut(nil); withExtendedLifetime(coordinator) {} }
      var now = ContinuousClock.now
      view.editorHistory.clockNow = { now }
      var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
      func next() -> UInt64 {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return seed >> 16
      }
      let alphabet = ["a", "b", "한", "🌱", "*", "#"]
      func logical() -> String {
        HaruBlockSentinel.logicalString(of: view.textStorage!)
      }
      view.setSelectedRange(NSRange(location: (initial as NSString).length, length: 0))
      for _ in 0..<40 {
        now = now.advanced(by: .milliseconds(next() % 2 == 0 ? 80 : 700))
        let length = (logical() as NSString).length
        switch next() % 10 {
        case 0..<4:
          let ch = alphabet[Int(next() % UInt64(alphabet.count))]
          view.insertText(ch, replacementRange: NSRange(location: NSNotFound, length: 0))
        case 4..<7:
          if view.selectedRange().location > 0 { view.deleteBackward(nil) }
        case 7..<9:
          let position = Int(next() % UInt64(length + 1))
          view.setSelectedRange(NSRange(location: position, length: 0))
        default:
          let position = Int(next() % UInt64(length + 1))
          view.setSelectedRange(NSRange(location: min(position, length), length: 0))
          if position < length { view.deleteForward(nil) }
        }
      }
      let finalText = logical()
      let events = view.editorHistory.undoDepth
      var undone = 0
      while view.editorHistory.canUndo {
        view.undoManager?.undo()
        undone += 1
      }
      let restoredInitial = logical() == initial
      var redone = 0
      while view.editorHistory.canRedo {
        view.undoManager?.redo()
        redone += 1
      }
      let restoredFinal = logical() == finalText
      report("property.undoAllRedoAllRoundTrip",
        events > 0 && undone == events && redone == events && restoredInitial && restoredFinal,
        "events=\(events) undone=\(undone) redone=\(redone) initialOK=\(restoredInitial) finalOK=\(restoredFinal) text=\(logical().debugDescription)")
    }

    assertions.append(contentsOf: checks)
  }

  // Measure synchronous editing through the production delegate. The frame
  // counters are main-thread budgets, not a count of compositor presentations.
  static func runEditingFrames(quick: Bool, assertions: inout [[String: Any]]) {
    let host = makeHost(plainDocument(bytes: 10 * 1024))
    let view = host.view
    let coordinator = WritingView.Coordinator(Binding(get: { "" }, set: { _ in }))
    view.delegate = coordinator
    defer { host.window.orderOut(nil); withExtendedLifetime(coordinator) {} }
    var samples: [String: [Double]] = [:]
    var failures: [String] = []
    var count = 0
    var semantic = SemanticBlocks(body: view.string, runs: view.currentSemanticRuns(), embeds: [], previous: nil, edit: nil)
    coordinator.documentChanged = { snapshot in
      count += 1
      semantic = SemanticBlocks(body: snapshot.body, runs: snapshot.runs, embeds: snapshot.embeds,
        previous: semantic, edit: snapshot.edit)
    }
    func measure(_ name: String, _ action: () -> Void) {
      let before = count
      let start = nowNanos()
      action()
      samples[name, default: []].append(ms(nowNanos() - start))
      if count != before + 1 { failures.append(name) }
    }
    let end = NSRange(location: NSNotFound, length: 0)
    for _ in 0..<(quick ? 8 : 60) {
      view.setSelectedRange(NSRange(location: view.textStorage!.length, length: 0))
      measure("typing") { view.insertText("x", replacementRange: end) }
      measure("return") { view.insertNewline(nil) }
      measure("backspace") { view.deleteBackward(nil) }
      view.breakUndoCoalescing()
      pump(0.002)
      let clipboard = Formatting.clipboardItem(NSAttributedString(
        string: "한글 🌱", attributes: [RichRun.key("bold"): "1"]))
      measure("richPaste") {
        guard let fragment = Formatting.readNativeFragment(clipboard) else {
          failures.append("decode")
          return
        }
        view.pasteNativeFragment(fragment)
      }
      measure("undo") { view.undoManager?.undo() }
      measure("redo") { view.undoManager?.redo() }
      view.setSelectedRange(NSRange(location: 0, length: 4))
      measure("format") { view.applyStyle(WritingAction.inline[0]) }
      pump(0.002)
    }
    var metrics: [String: Any] = [:]
    for (name, times) in samples {
      metrics[name] = ["p50Ms": percentile(times, 0.5), "p95Ms": percentile(times, 0.95),
        "maxMs": times.max() ?? 0, "frameBudget": frameBudget(times)] as [String: Any]
    }
    results["editingFrames"] = metrics
    let reopened = (try? JSONEncoder().encode(semantic)).flatMap { try? JSONDecoder().decode(SemanticBlocks.self, from: $0) }
    assertions.append(["name": "semantic.incrementalEditingRoundTrip",
      "pass": reopened?.blocks.map(\.text).joined() == view.string && reopened?.runs == view.currentSemanticRuns(),
      "detail": "blocks=\(semantic.blocks.count)"])
    assertions.append(["name": "transaction.singlePublicationPerAction", "pass": failures.isEmpty,
      "detail": "publications=\(count) failures=\(failures.prefix(8))"])
  }

  static func frameBudget(_ times: [Double]) -> [String: Int] {
    ["over120Hz": times.filter { $0 > 1000.0 / 120 }.count,
     "over60Hz": times.filter { $0 > 1000.0 / 60 }.count,
     "samples": times.count]
  }

  // The semantic fixture's body has already lost its block boundaries.
  // Generate Markdown directly for workloads that exercise the importer.
  static func mixedMarkdown(bytes target: Int) -> String {
    var source = ""
    var section = 0
    while source.utf8.count < target {
      section += 1
      source += """
        ## Section \(section) notes

        Paragraph \(section) describes **important** details with *emphasis*, inline `code`, underline and a link to https://example.org/\(section) while mixing 한글 and 🌱 text.

        - Bullet \(section) with a short actionable item

        1. Numbered \(section) detail line with a little more text to wrap if needed.

        > Quoted observation \(section) remains calm and readable.

        > [!NOTE]
        > Callout note \(section) keeps its card treatment.

        ```swift
        func demo\(section)() {
          let value = \(section)
          print("value: \\(value)")
        }
        ```

        | Task | Estimate | Status |
        | --- | --- | --- |
        | Implementation \(section) | \(section * 15)m | Active |


        """
    }
    return source
  }

  static func checkMixedMarkdown(_ doc: RichDocument) {
    let text = doc.body as NSString
    let notes = doc.runs.filter { $0.kind == "quote" && $0.value == "NOTE" }
      .map { text.substring(with: $0.range) }.filter { $0.contains("Callout note ") }
    let paragraphs = doc.body.components(separatedBy: " describes important details").count - 1
    precondition(paragraphs > 0 && notes.count == paragraphs && notes.allSatisfy {
      !$0.contains("Paragraph ") && !$0.contains("func demo") && !$0.contains("\u{fffc}")
    }, "Synthetic callout escaped its paragraph")
  }

  static let richFixture = """
    # Release notes 한글 🌱

    > [!NOTE]
    > Review **changes** and [documentation](https://example.org).

    | Task | Status |
    | --- | --- |
    | Review | Open |

    ```mermaid
    flowchart LR
      A[Plan] --> B[Ship]
    ```

    $$
    \\frac{a}{b}
    $$

    ---

    """

  /// Opt-in mixed interaction workload for reproducing editor stalls that are
  /// easy to miss in the deterministic frame suite. Optionally pass
  /// `--stress-markdown <path>` to use an external Markdown corpus.
  static func runStressWorkload(markdownPath: String?, quick: Bool) {
    let source: String
    if let markdownPath {
      guard let data = try? Data(contentsOf: URL(fileURLWithPath: markdownPath)),
        let loaded = String(data: data, encoding: .utf8), !loaded.isEmpty else {
        print("Unable to read the requested Markdown corpus")
        exit(2)
      }
      source = loaded
    } else {
      source = mixedMarkdown(bytes: 1024 * 1024)
    }
    let mixed = CommandLine.arguments.contains("--rich-blocks")
    let corpus = mixed ? String(repeating: richFixture + "\n", count: 32) + source : source
    let imported = RichDocument.pasted(corpus)
    if markdownPath == nil { checkMixedMarkdown(imported) }
    let host = makeHost(Document(name: "interaction-stress", body: imported.body, runs: imported.runs, embeds: imported.embeds))
    let view = host.view
    defer { host.window.orderOut(nil) }
    let returnStart = (view.string as NSString).length
    view.setSelectedRange(NSRange(location: returnStart, length: 0))
    view.doCommand(by: NSSelectorFromString("insertNewline:"))
    let afterFirstReturn = view.selectedRange()
    view.doCommand(by: NSSelectorFromString("insertNewline:"))
    let afterSecondReturn = view.selectedRange()
    let doubleReturnTextAndSelectionValid = afterFirstReturn.location == returnStart + 1
      && afterSecondReturn.location == returnStart + 2
      && ((view.string as NSString).substring(with: NSRange(location: returnStart, length: 2)) == "\n\n")
    var doubleReturnCaretRect: NSRect?
    if let layout = view.textLayoutManager,
      let content = layout.textContentManager,
      let location = content.location(content.documentRange.location, offsetBy: afterSecondReturn.location),
      let caretRange = NSTextRange(location: location, end: location)
    {
      layout.ensureLayout(for: caretRange)
      layout.enumerateTextSegments(in: caretRange, type: .selection, options: .rangeNotRequired) {
        _, segment, _, _ in
        doubleReturnCaretRect = segment
        return false
      }
    }
    var samples: [String: [Double]] = [:]
    func measure(_ label: String, _ action: () -> Void) {
      let start = nowNanos()
      action()
      samples[label, default: []].append(ms(nowNanos() - start))
    }
    let end = NSRange(location: NSNotFound, length: 0)
    let shortLines = quick ? 24 : 160
    for i in 0..<shortLines {
      view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
      measure("mixedShortLine") { view.insertText(i.isMultiple(of: 3) ? "Tab\tinline /eq @today" : "short 한글 line \(i)", replacementRange: end) }
      if i.isMultiple(of: 4) { measure("return") { view.doCommand(by: NSSelectorFromString("insertNewline:")) } }
      if i.isMultiple(of: 7) { measure("tab") { view.doCommand(by: NSSelectorFromString("insertTab:")) } }
      if i.isMultiple(of: 9) { view.breakUndoCoalescing() }
    }
    let koreanCount = quick ? 120 : 1200
    for _ in 0..<koreanCount {
      measure("koreanJamo") { view.insertText("ㅎ", replacementRange: end) }
    }
    for _ in 0..<(quick ? 40 : 300) {
      measure("returnSpam") { view.doCommand(by: NSSelectorFromString("insertNewline:")) }
    }
    let longRun = String(repeating: "unbroken-text-ㅎ-", count: quick ? 300 : 6000)
    measure("longUnbrokenInsert") { view.insertText(longRun, replacementRange: end) }

    // Simulate drag-selection updates across a large document, then cut and
    // paste the entire rich fragment and format it as one selection.
    let fullRange = NSRange(location: 0, length: (view.string as NSString).length)
    let dragSteps = quick ? 20 : 120
    for step in 0...dragSteps {
      let length = fullRange.length * step / dragSteps
      measure("selectionDrag") { view.setSelectedRange(NSRange(location: 0, length: length)) }
    }
    let complete = NSRange(location: 0, length: (view.string as NSString).length)
    view.setSelectedRange(complete)
    let beforeCut = view.string
    let beforeRuns = RichDocument.runs(in: view.textStorage!)
    let board = view.editorBoard
    defer { board.releaseGlobally() }
    measure("wholeDocumentCopy") { view.copy(nil) }
    precondition(board.availableType(from: [Formatting.nativeFragmentType]) != nil)
    // Cut includes writing the clipboard. Also time the external representation
    // separately so an in-process shortcut cannot hide an invalid export.
    measure("wholeDocumentCut") { view.cut(nil) }
    precondition(view.string.isEmpty)
    measure("wholeDocumentPaste") { view.paste(nil) }
    let pastedRuns = RichDocument.runs(in: view.textStorage!)
    let wholeDocumentPasteSucceeded = view.string == beforeCut && pastedRuns == beforeRuns
    if !wholeDocumentPasteSucceeded {
      let first = zip(beforeRuns, pastedRuns).first { $0 != $1 }
      let summary = "textEqual=\(view.string == beforeCut) runs=\(beforeRuns.count)->\(pastedRuns.count) firstMismatch=\(String(describing: first).prefix(240))"
      FileHandle.standardError.write(Data(summary.utf8))
    }
    measure("externalExport") {
      guard let item = board.pasteboardItems?.first,
        let fragment = Formatting.readNativeFragment(item), fragment.text == beforeCut,
        item.string(forType: .string) != nil,
        item.data(forType: .html) != nil else { fatalError("Invalid external clipboard") }
    }
    // Verify a subsequent change of ownership bypasses the in-process
    // snapshot, even when pasting into the same editor after clearing it.
    let scratch = makeHost(Document(name: "clipboard-owner", body: String(repeating: "a", count: 33_000),
      runs: [], embeds: []))
    let other = scratch.view
    defer { other.editorBoard.releaseGlobally(); scratch.window.orderOut(nil) }
    other.selectAll(nil)
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    other.applyStyle(WritingAction.inline[0])
    other.cut(nil)
    precondition(other.string.isEmpty)
    other.paste(nil)
    precondition(other.textStorage?.attribute(RichRun.key("bold"), at: 0, effectiveRange: nil) != nil)
    other.selectAll(nil)
    other.cut(nil)
    precondition(other.string.isEmpty)
    other.editorBoard.clearContents()
    other.editorBoard.setString("replacement ㅎ", forType: .string)
    other.paste(nil)
    precondition(other.string == "replacement ㅎ")
    let restored = (view.string as NSString).length
    view.setSelectedRange(NSRange(location: 0, length: restored))
    measure("wholeDocumentFormat") { view.applyStyle(WritingAction.inline[0]) }

    var report: [String: Any] = ["sourceBytes": corpus.utf8.count, "quick": quick,
      "doubleReturnTextAndSelectionValid": doubleReturnTextAndSelectionValid,
      "doubleReturnCaretRect": doubleReturnCaretRect.map { "\($0)" } ?? "unavailable",
      "doubleReturnCaretGeometryValid": (doubleReturnCaretRect?.height ?? 0) > 0,
      "wholeDocumentPasteSucceeded": wholeDocumentPasteSucceeded,
      "doubleReturnSelection": "\(afterFirstReturn) -> \(afterSecondReturn)"]
    for (name, values) in samples {
      report[name] = ["samples": values.count, "p50Ms": percentile(values, 0.5),
        "p95Ms": percentile(values, 0.95), "maxMs": values.max() ?? 0] as [String: Any]
    }
    if let encoded = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) {
      print(String(decoding: encoded, as: UTF8.self))
    }
    guard doubleReturnTextAndSelectionValid, (doubleReturnCaretRect?.height ?? 0) > 0,
      wholeDocumentPasteSucceeded, restored > 0, view.string == beforeCut else { exit(1) }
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
      let scrollStart = nowNanos()
      clip.scroll(to: NSPoint(x: 0, y: offset))
      host.scroll.reflectScrolledClipView(clip)
      // Mirror AppKit's layout-before-display order. Direct draw calls
      // otherwise leave TextKit's viewport behind the clip view.
      host.scroll.layoutSubtreeIfNeeded()
      let rect = NSRect(x: 0, y: offset, width: width, height: viewportHeight)
      let scrollTime = ms(nowNanos() - scrollStart)
      times.append(scrollTime + renderSlice(host.view, rect: rect))
    }
    let snapshot = HaruEditorStats.shared.snapshot()
    var result: [String: Any] = [
      "label": label,
      "frames": frames,
      "frameBudget": frameBudget(times),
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
    host.scroll.layoutSubtreeIfNeeded()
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
      if i == 11 { host.view.undoManager?.undo() }
      host.scroll.layoutSubtreeIfNeeded()
      typeTimes.append(ms(nowNanos() - t))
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
        if i == 4 { host.view.undoManager?.undo() }
        host.scroll.layoutSubtreeIfNeeded()
        styleTimes.append(ms(nowNanos() - t))
      }
    }

    // Measure live dragging separately from committed width changes. Include
    // final reflow so clipping during the drag cannot hide a slow commit.
    var dragWidths: [Double] = []
    let oldWidth = host.view.frame.width
    host.view.viewWillStartLiveResize()
    for step in 1...24 {
      let start = nowNanos()
      host.resize(to: oldWidth - CGFloat(step * 3))
      dragWidths.append(ms(nowNanos() - start))
    }
    let release = nowNanos()
    host.view.viewDidEndLiveResize()
    let endResize = nowNanos()
    host.view.layoutSubtreeIfNeeded()
    let releaseMs = ms(nowNanos() - release)
    let dragP95 = percentile(dragWidths, 0.95)
    assertions.append(["name": "\(doc.name).liveResize.drag", "pass": max(dragP95, releaseMs) <= 1000.0 / 120,
      "detail": "p95=\(dragP95)ms release=\(releaseMs)ms"])
    precondition(host.view.textContainer?.widthTracksTextView == true)
    precondition(abs((host.view.textContainer?.size.width ?? 0) - host.view.bounds.width
      + 2 * host.view.textContainerInset.width) < 1)

    // Window/editor width resize.
    var resizeTimes: [Double] = []
    for w in [CGFloat(600), 640, 680, 620, 680] {
      let t = nowNanos()
      host.resize(to: w)
      resizeTimes.append(ms(nowNanos() - t))
    }

    let result: [String: Any] = [
      "bytes": doc.body.utf8.count,
      "loadMs": loadMs,
      "contentHeight": host.contentHeight,
      "steadyScroll": steady,
      "rapidScroll": rapid,
      "typingAtEOF": [
        "frameBudget": frameBudget(typeTimes),
        "p50Ms": percentile(typeTimes, 0.5),
        "p95Ms": percentile(typeTimes, 0.95),
        "counters": typedSnapshot.counters,
      ],
      "pointerMovement": [
        "frameBudget": frameBudget(moveTimes),
        "p50Ms": percentile(moveTimes, 0.5),
        "p95Ms": percentile(moveTimes, 0.95),
        "counters": moveSnapshot.counters,
      ],
      "formatting": [
        "frameBudget": frameBudget(styleTimes),
        "p50Ms": percentile(styleTimes, 0.5),
        "p95Ms": percentile(styleTimes, 0.95),
        "counters": HaruEditorStats.shared.snapshot().counters,
      ],
      "liveResize": ["maxMs": dragWidths.max() ?? 0, "firstMs": dragWidths[0], "p95Ms": percentile(dragWidths, 0.95), "releaseMs": releaseMs,
        "endResizeMs": ms(endResize - release), "postResizeLayoutMs": releaseMs - ms(endResize - release),
        "frameBudget": frameBudget(dragWidths)],
      "widthResize": [
        "frameBudget": frameBudget(resizeTimes),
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
    let sample = String(repeating: "let sample = 42 // 한글 e\u{301} 🌱\n", count: 256)
    let native = HaruCodeHighlightCache.tokens(language: "swift", source: sample)
    let storage = NSTextStorage(string: "[" + sample + "]")
    let slice = storage.mutableString.substring(with: NSRange(location: 1, length: storage.length - 2))
    let bridged = HaruCodeHighlightCache.cachedTokens(language: "swift", source: slice)
    assertions.append(["name": "highlight.nativeAndStorageSliceMatch",
      "pass": !native.isEmpty && native == bridged, "detail": "tokens=\(native.count)"])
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
    let view = NativeTextSystem.makeEditor()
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
    let length = HaruBlockSentinel.logicalLength(of: host.view.textStorage!)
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
      "frameBudget": frameBudget(times),
      "typingP50Ms": percentile(times, 0.5),
      "typingP95Ms": percentile(times, 0.95),
      "flushMs": flushMs,
      "scheduledWrites": writes,
      "counters": afterFlush.counters,
    ]
  }

  // MARK: - Incremental fits-content height

  // A cold fitted editor must agree with TextKit after explicit full layout,
  // including the trailing caret line and all spans used by incremental edits.
  static func runOpeningHeight(assertions: inout [[String: Any]]) {
    let samples = ["", "\n", "Heading\n\n", "No terminal newline",
      String(repeating: "하루 👩🏽‍💻 café مرحبا world\n", count: 16),
      String(repeating: "Text that wraps across multiple lines. ", count: 45)]
    var failures = [String]()
    for (index, text) in samples.enumerated() {
      for width: CGFloat in [110, 320, 544.5, 680] {
        let view = NativeTextSystem.makeEditor()
        view.frame = CGRect(x: 0, y: 0, width: width, height: 300)
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        view.baseFont = HaruDocumentTypography.bodyFont()
        view.loadRich(text, runs: [], embeds: [])
        guard let layout = view.textLayoutManager else {
          failures.append("missing layout manager")
          continue
        }
        func measure() -> WritingView.HeightMeasurement {
          WritingView.fullHeightMeasurement(layout: layout, textLength: text.utf16.count,
            inset: view.textContainerInset)
        }
        let cold = measure()
        layout.ensureLayout(for: layout.documentRange)
        let settled = measure()
        if cold.height != settled.height || cold.rawHeight != settled.rawHeight
          || cold.fragments != settled.fragments {
          failures.append("sample \(index) at \(width) pt")
        }
      }
    }
    assertions.append(["name": "openingHeight.coldMatchesSettled", "pass": failures.isEmpty,
      "detail": failures.joined(separator: ", ")])
  }

  static func checkPublicationBody(assertions: inout [[String: Any]]) {
    let projection = EditorProjection()
    let prefix = String(repeating: "한", count: 33_000)
    let storage = NSTextStorage(string: prefix + "😀")
    let end = NSRange(location: 33_000, length: 2)
    func matches(_ expected: String) -> Bool {
      projection.publication(in: storage).body.utf16.elementsEqual(expected.utf16)
    }
    let initial = matches(prefix + "😀")
    storage.addAttribute(.foregroundColor, value: NSColor.red, range: end)
    projection.recordAttributes(in: end)
    let styled = matches(prefix + "😀")
    storage.beginEditing()
    storage.replaceCharacters(in: end, with: "e\u{301}")
    let pending = matches(prefix + "e\u{301}")
    storage.endEditing()
    let committed = matches(prefix + "e\u{301}")
    storage.replaceCharacters(in: end, with: "ab")
    let replaced = matches(prefix + "ab")
    let other = NSTextStorage(string: prefix + "cd")
    let switched = projection.publication(in: other).body == prefix + "cd"
    assertions.append(["name": "projection.largePublicationBody",
      "pass": initial && styled && pending && committed && replaced && switched])
  }

  static func checkEmptyBlockHints(assertions: inout [[String: Any]]) {
    let view = NativeTextSystem.makeEditor()
    view.loadRich("\n\n\n\ntext\n", runs: [], embeds: [])
    let storage = view.textStorage!
    let fence = RichRun.key("fence")
    let quote = RichRun.key("quote")
    let blank = NSRange(location: 1, length: 2)
    storage.addAttribute(fence, value: "swift", range: blank)
    storage.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 2, length: 1))
    storage.addAttribute(quote, value: "1", range: NSRange(location: 3, length: 6))
    let initial = view.emptyBlock("fence", at: 0) == nil
      && view.emptyBlock("fence", at: 1) == "swift"
      && view.emptyBlock("fence", at: 2) == nil
      && view.emptyBlock("quote", at: 3) == nil
    storage.removeAttribute(fence, range: blank)
    storage.removeAttribute(quote, range: NSRange(location: 4, length: 5))
    let updated = view.emptyBlock("fence", at: 1) == nil && view.emptyBlock("quote", at: 3) == "1"
    assertions.append(["name": "draw.emptyBlockHints", "pass": initial && updated,
      "detail": "initial=\(initial) updated=\(updated)"])
  }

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
    let edits = (quick ? ["x", "\n", "y", "\n", "z", "\n"] : ["x", "\n", "y", "\n", "z", "\n", "w", "v", "\n", "\n", "u", "\n"]) + ["\n", "\n"]
    var times: [Double] = []
    var mismatches = 0
    var example = ""
    let start = HaruBlockSentinel.logicalLength(of: host.view.textStorage!)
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
    let caretLocation = (host.view.string as NSString).length
    var eofCaretRect: NSRect?
    if let content = layout.textContentManager,
      let location = content.location(content.documentRange.location, offsetBy: caretLocation),
      let caretRange = NSTextRange(location: location, end: location)
    {
      layout.ensureLayout(for: caretRange)
      layout.enumerateTextSegments(in: caretRange, type: .selection, options: .rangeNotRequired) {
        _, segment, _, _ in
        eofCaretRect = segment
        return false
      }
    }
    let eofCaretFitsMeasuredHeight = caretLocation == cached.textLength
      && (eofCaretRect?.height ?? 0) > 0
      && (eofCaretRect?.maxY ?? .greatestFiniteMagnitude) <= cached.rawHeight + 0.5
    if !eofCaretFitsMeasuredHeight {
      mismatches += 1
      if example.isEmpty { example = "EOF caret outside measured height rect=\(String(describing: eofCaretRect)) height=\(cached.rawHeight)" }
    }
    // Remove the trailing newline, then the remaining multi-line suffix.
    // The collapsed selection is at EOF in both cases.
    let eofLogical = HaruBlockSentinel.logicalLength(of: host.view.textStorage!)
    for lowerBound in [eofLogical - 1, start] {
      let currentLogical = HaruBlockSentinel.logicalLength(of: host.view.textStorage!)
      guard lowerBound >= 0, lowerBound < currentLogical else {
        mismatches += 1
        break
      }
      host.view.setSelectedRange(NSRange(location: lowerBound, length: currentLogical - lowerBound))
      host.view.deleteBackward(nil)
      guard let oldEdit = host.view.lastLayoutEditOldRange,
        let edit = host.view.lastLayoutEditRange,
        let local = WritingView.localLayoutRange(view: host.view, edit: edit),
        let storage = host.view.textStorage,
        HaruBlockSentinel.logicalLength(of: storage) == lowerBound,
        let measured = WritingView.measureIncrementalHeight(
          layout: layout, cached: cached, oldEdit: oldEdit, newEdit: edit,
          localRange: local, textLength: storage.length, inset: inset)
      else {
        mismatches += 1
        if example.isEmpty { example = "missing EOF deletion measurement" }
        break
      }
      let full = WritingView.fullHeightMeasurement(layout: layout, textLength: storage.length, inset: inset)
      if abs(measured.height - full.height) > 0.5 || measured.fragments.count != full.fragments.count {
        mismatches += 1
        if example.isEmpty { example = "backspace local=\(measured.height) full=\(full.height)" }
      }
      cached = measured
    }
    assertions.append([
      "name": "height.incrementalMatchesFullLayoutAndEOFDoubleReturnCaret",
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
      "eofCaretRect": String(describing: eofCaretRect),
      "eofCaretFitsMeasuredHeight": eofCaretFitsMeasuredHeight,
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

  // Drive SwiftUI controls in the mounted editor. Network checks are opt-in.
  static func auditEmbed(_ target: String, in view: ListTextView, assertions: inout [[String: Any]]) {
    func wait(_ seconds: Double, _ ready: () -> Bool) -> Bool {
      let deadline = Date().addingTimeInterval(seconds)
      while !ready() && Date() < deadline { pump(0.01) }
      return ready()
    }
    func find<T: NSView>(_ type: T.Type, in node: NSView?) -> T? {
      guard let node else { return nil }
      if let match = node as? T { return match }
      for child in node.subviews {
        if let match = find(type, in: child) { return match }
      }
      return nil
    }
    func press(_ label: String, in node: NSView) -> Bool {
      guard node.identifier?.rawValue == "EmbedTest." + label else {
        return node.subviews.contains { press(label, in: $0) }
      }
      guard let window = node.window, !node.bounds.isEmpty else { return false }
      let point = node.convert(NSPoint(x: node.bounds.midX, y: node.bounds.midY), to: nil)
      for kind in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
        guard let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { return false }
        if kind == .leftMouseUp { NSApp.postEvent(event, atStart: true) }
        else { NSApp.sendEvent(event) }
      }
      if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
        NSApp.sendEvent(up)
      }
      pump(0.08)
      return true
    }
    func check(_ name: String, _ passed: Bool, _ detail: String = "") {
      assertions.append(["name": name, "pass": passed, "detail": detail])
    }
    view.insertText("Above\n", replacementRange: NSRange(location: NSNotFound, length: 0))
    if target == "pdf" {
      let page = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 480))
      let doc = PDFDocument(data: page.dataWithPDF(inside: page.bounds))!
      doc.insert(doc.page(at: 0)!.copy() as! PDFPage, at: 1)
      view.attach?(doc.dataRepresentation()!, "Reader.pdf")
    } else if let url = WebBookmark.url(target) {
      view.insertBookmark(url, label: "")
    }
    pump(0.25)
    guard let (offset, _) = view.currentEmbeds().first, let storage = view.textStorage,
      let card = storage.attribute(.attachment, at: offset, effectiveRange: nil) as? HaruEmbedAttachment,
      let host = card.mediaHost else { check("mount", false); return }
    let original = host.frame
    if target == "pdf" {
      check("read", press("Read", in: host), "frame=\(host.frame) expanded=\(card.expanded)")
      pump(0.35)
      let reader = find(PDFView.self, in: host)
      reader?.goToLastPage(nil)
      pump(0.15)
      check("pdf.pages", reader?.document?.pageCount == 2 && reader?.currentPage === reader?.document?.page(at: 1) && host.bounds.height == 480, "frame=\(host.frame) reader=\(reader != nil) expanded=\(card.expanded)")
    } else {
      guard wait(2, { card.bookmark != nil }) else { check("bookmark", false); return }
      let selection = view.selectedRange()
      let origin = view.visibleRect.origin
      let preview = press("Load preview", in: host)
      var unstable = 0
      let deadline = Date().addingTimeInterval(12)
      while preview && card.bookmark?.metadata == nil && Date() < deadline {
        pump(1.0 / 120)
        if host.frame != original || host.window == nil || view.selectedRange() != selection ||
            view.visibleRect.origin != origin || host !== card.mediaHost { unstable += 1 }
      }
      let link = card.bookmark
      let title = link?.metadata?.title ?? ""
      let local = link?.url.host == "127.0.0.1"
      check("preview", preview && !title.isEmpty && (!local || (title == "Haru OG test" && link?.thumbnail != nil)),
        "pressed=\(preview) title=\(title) image=\(link?.thumbnail != nil) detail=\(link?.detail ?? "")")
      check("preview.stability", unstable == 0 && preview, "unstable=\(unstable)")
      check("embed", press("Embed", in: host))
      guard wait(12, {
        guard let web = find(WKWebView.self, in: host) else { return false }
        return !web.isLoading && web.url != nil && web.bounds.height > 0
      }), let web = find(WKWebView.self, in: host) else { check("web.load", false); return }
      pump(0.6)
      func script(_ source: String) -> String {
        var output: String?
        web.evaluateJavaScript(source) { value, error in output = value as? String ?? error?.localizedDescription ?? "" }
        _ = wait(3) { output != nil }
        return output ?? ""
      }
      let youtube = link?.readerURL.host == "www.youtube-nocookie.com"
      let content = script("document.title + ' ' + document.body.innerText.slice(0,120)")
      check("web.content", !content.isEmpty && (!local || content.contains("Local reader")) && host.bounds.height == 440,
        "\(web.bounds) \(content)")
      if youtube {
        if link?.readerURL.lastPathComponent == "jNQXAC9IVRw" {
          check("video.title", title == "Me at the zoo", title)
        }
        // Let the player finish installing its controls. Exercise the visible
        // play target without depending on a provider-specific CSS class.
        let ready = wait(5) {
          script("String(!!document.querySelector('video') && !!document.elementFromPoint(innerWidth/2,innerHeight/2))") == "true"
        }
        guard ready else { check("player.ready", false); return }
        _ = script("document.querySelector('video').muted=true; document.elementFromPoint(innerWidth/2,innerHeight/2).click(); 'play'")
        let playing = wait(10) {
          pump(0.1)
          return script("String(document.querySelector('video')?.currentTime > 0.2)") == "true"
        }
        let state = script("JSON.stringify([document.querySelector('video')?.currentTime,document.body.innerText.slice(0,220)])")
        _ = script("document.querySelector('video').pause(); 'paused'")
        check("player", playing, state)
      }
      _ = script("window.haruCheck = 'alive'")
      view.setSelectedRange(NSRange(location: 1, length: 0))
      for _ in 0..<8 {
        view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        pump(1.0 / 60)
        if host.window == nil || find(WKWebView.self, in: card.mediaHost) !== web { unstable += 1 }
      }
      check("web.continuity", unstable == 0 && script("window.haruCheck") == "alive", "unstable=\(unstable)")
    }
    check("collapse", press("Close", in: card.mediaHost ?? host))
    pump(0.2)
    check("restored", !card.expanded && card.mediaHost?.bounds.height == original.height)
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
    // Multi-paragraph formatting can cover earlier, shorter marks of other kinds.
    let formatted = Todo(title: "Crossing styles")
    library.save(formatted)
    let body = "Before\nHeading\nIn particular 🌱\nㅎㅎㅎㅎㅎ\nAfter"
    let ns = body as NSString
    func mark(_ kind: String, _ text: String, _ value: String = "1") -> RichRun {
      let span = ns.range(of: text)
      return RichRun(kind: kind, start: span.location, length: span.length, value: value)
    }
    let bold = mark("bold", "\nIn particular 🌱\nㅎㅎ")
    let inner = [mark("code", "In"), mark("heading", "Heading\n"), mark("italic", "particular 🌱"),
                 mark("url", "In particular", "https://example.org")]
    let styles = [bold] + inner
    library.updateBodyAndEmbeds(body, embeds: [], for: formatted.id, runs: inner)
    library.flushDocumentWrites()
    library.updateBodyAndEmbeds(body, embeds: [], for: formatted.id, runs: styles,
      edit: EditorPositionMap(removed: bold.range, insertedLength: bold.length))
    library.flushDocumentWrites()
    let check = TaskList()
    for _ in 0..<200 where !check.ready { pump(0.01) }
    let saved = check.item(formatted.id)
    let fragment = SemanticBlocks(body: body, runs: styles, embeds: [], previous: nil, edit: nil, clipboard: true)
    let decoded = (try? JSONEncoder().encode(fragment)).flatMap { try? JSONDecoder().decode(SemanticBlocks.self, from: $0) }
    assertions.append(["name": "acceptance.crossingStylesSaveReopenAndClipboard",
      "pass": saved?.body == body && saved?.richRuns == styles && decoded?.runs == styles && !library.hasDrafts,
      "detail": library.lastWriteFailure?.underlyingError ?? "clipboard=\(decoded?.runs == styles)"])
    // These strings compare equal in Swift but have different UTF-16 offsets.
    let unicode = Todo(title: "Unicode edit")
    library.save(unicode)
    let composed = "가 é"
    let decomposed = "\u{1100}\u{1161} e\u{301}"
    library.updateBodyAndEmbeds(composed, embeds: [], for: unicode.id, runs: [])
    library.flushDocumentWrites()
    library.updateBodyAndEmbeds(decomposed, embeds: [], for: unicode.id, runs: [],
      edit: EditorPositionMap(removed: NSRange(location: 0, length: composed.utf16.count),
        insertedLength: decomposed.utf16.count))
    library.flushDocumentWrites()
    let reopenedUnicode = TaskList()
    for _ in 0..<200 where !reopenedUnicode.ready { pump(0.01) }
    let exact = reopenedUnicode.item(unicode.id)?.body.utf8.elementsEqual(decomposed.utf8) == true
    assertions.append(["name": "acceptance.unicodeRepresentationPersists",
      "pass": exact, "detail": "exact=\(exact)"])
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
        text: .init(
          get: { (library.item(initialRow.id) ?? initialRow).body },
          set: { library.replacePlainText($0, for: initialRow.id) }),
        query: "", focusTitle: {}))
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

    if let i = CommandLine.arguments.firstIndex(of: "--embed-audit"), i + 1 < CommandLine.arguments.count {
      defer { window.orderOut(nil) }
      auditEmbed(CommandLine.arguments[i + 1], in: textView, assertions: &assertions)
      return
    }
    if CommandLine.arguments.contains("--window-audit") {
      let menu = NSMenu()
      let application = NSMenuItem()
      application.submenu = NSMenu()
      application.submenu?.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
      menu.addItem(application)
      let edit = NSMenuItem()
      edit.submenu = NSMenu(title: "Edit")
      for (label, selector, key) in [("Cut", #selector(NSText.cut(_:)), "x"),
                                     ("Copy", #selector(NSText.copy(_:)), "c"),
                                     ("Paste", #selector(NSText.paste(_:)), "v"),
                                     ("Select All", #selector(NSText.selectAll(_:)), "a")] {
        edit.submenu?.addItem(withTitle: label, action: selector, keyEquivalent: key)
      }
      menu.addItem(edit)
      NSApp.mainMenu = menu
      window.title = "Haru Editor Audit"
      window.center()
      window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      textView.insertText("Window audit", replacementRange: NSRange(location: NSNotFound, length: 0))
      for _ in 0..<2 {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
          isARepeat: false, keyCode: 36)!
        window.sendEvent(event)
        pump(0.05)
      }
      precondition(textView.string.hasSuffix("\n\n"))
      let caret = textView.firstRect(forCharacterRange: textView.selectedRange(), actualRange: nil)
      precondition(caret.height > 0 && window.frame.intersects(caret.insetBy(dx: -1, dy: 0)))
      print("Window caret", caret)
      textView.attach?(makeTestPNG(width: 420, height: 170), "Window audit.png")
      pump(0.3)
      window.setContentSize(NSSize(width: 820, height: 650))
      pump(0.2)
      print("Window embeds", textView.currentEmbeds().count)
      fflush(stdout)
      NSApp.run()
      return
    }

    if CommandLine.arguments.contains("--bookmark-audit") {
      defer { window.orderOut(nil) }
      let url = URL(string: "https://github.com/example/project/pull/42")!
      let link = WebBookmark(url: url, label: "")
      let valid = link.data.flatMap(WebBookmark.read)?.title == "example/project · PR #42"
        && WebBookmark.url("javascript:alert(1)") == nil
        && WebBookmark.url("https://user:pass@example.com") == nil
        && WebBookmark(url: URL(string: "https://youtu.be/abcdefghijk")!, label: "").readerURL.host == "www.youtube-nocookie.com"
        && WebBookmark(url: URL(string: "https://team.slack.com/archives/C1/p123")!, label: "").title.hasPrefix("Slack message")
      assertions.append(["name": "bookmark.routing", "pass": valid])
      let start = CACurrentMediaTime()
      textView.insertBookmark(url, label: "")
      let elapsed = 1000 * (CACurrentMediaTime() - start)
      guard let (offset, _) = textView.currentEmbeds().first, let storage = textView.textStorage,
        let card = storage.attribute(.attachment, at: offset, effectiveRange: nil) as? HaruEmbedAttachment else {
        assertions.append(["name": "bookmark.insert", "pass": false])
        return
      }
      let selection = textView.selectedRange()
      // AppKit returns .zero for screen coordinates until the new attachment
      // host is mounted. Check local geometry immediately and every displayed
      // sample against the first frame, including missing hosts and carets.
      let immediate = textView.caretSelectionRect(for: selection)
      let origin = textView.visibleRect.origin
      var firstCaret: NSRect?
      var firstHost: NSView?
      var jumps = 0
      for _ in 0..<30 {
        pump(1.0 / 60)
        let caret = textView.firstRect(forCharacterRange: selection, actualRange: nil)
        if firstCaret == nil {
          firstCaret = caret
          firstHost = card.mediaHost
        }
        if textView.selectedRange() != selection || caret.height <= 0
          || abs(caret.minY - (firstCaret?.minY ?? 0)) > 1
          || firstHost == nil || firstHost !== card.mediaHost || firstHost?.bounds.height != 92
          || abs(textView.visibleRect.minY - origin.y) > 1
          || storage.attribute(.attachment, at: offset, effectiveRange: nil) as? HaruEmbedAttachment !== card {
          jumps += 1
        }
      }
      library.flushDocumentWrites()
      let persisted = library.item(seeded.id)?.attachments?[card.embedID]
      let savedData: Data? = persisted.flatMap { try? library.file($0.key, for: seeded.id) }
      let savedURL: URL? = savedData.flatMap { WebBookmark.read($0)?.url }
      assertions.append(["name": "bookmark.stability", "pass": (immediate?.height ?? 0) > 0 && jumps == 0 && savedURL == url && card.bookmark?.url == url,
        "jumps": jumps, "localCaretHeight": immediate?.height ?? 0, "insertMs": elapsed, "loaded": card.bookmark != nil, "saved": savedURL == url])
      card.restoreLink?(url, link.title)
      let restored = textView.string.contains(link.title) && textView.currentEmbeds().isEmpty
      textView.undoManager?.undo()
      assertions.append(["name": "bookmark.restoreUndo", "pass": restored && textView.currentEmbeds().count == 1])
      // Exercise the native container with an actual PDF and no remote requests.
      let page = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 480))
      let data = page.dataWithPDF(inside: page.bounds)
      textView.setSelectedRange(NSRange(location: storage.length, length: 0))
      textView.attach?(data, "Sample.pdf")
      pump(0.1)
      guard let (pdfOffset, _) = textView.currentEmbeds().last, pdfOffset != offset,
        let pdf = storage.attribute(.attachment, at: pdfOffset, effectiveRange: nil) as? HaruEmbedAttachment,
        pdf.kindRaw == "pdf" else {
        assertions.append(["name": "pdf.insert", "pass": false])
        return
      }
      let compactHeight = pdf.mediaHost?.bounds.height ?? 0
      pdf.expanded = true
      pdf.onReflow?()
      pump(0.15)
      let expandedHeight = pdf.mediaHost?.bounds.height ?? 0
      pdf.expanded = false
      pdf.onReflow?()
      pump(0.1)
      let finalHeight = pdf.mediaHost?.bounds.height ?? 0
      assertions.append(["name": "pdf.reflow", "pass": compactHeight > 0 && expandedHeight > compactHeight
        && abs(finalHeight - compactHeight) < 1 && PDFDocument(data: data)?.pageCount == 1,
        "heights": [compactHeight, expandedHeight, finalHeight]])
      return
    }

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
    let board = textView.editorBoard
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
        textView.attachmentMembership.contains(embedOffset)
        && textView.selectedRange() == NSRange(location: embedOffset, length: 1)
    }
    assertions.append([
      "name": "acceptance.immediateNativeImageSelection",
      "pass": immediateSelection,
      "detail": "selected=\(textView.attachmentMembership.contains(embedOffset)) range=\(textView.selectedRange()) hostPresent=\(attachment?.mediaHost != nil)",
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
          text: .init(
            get: { (reopened.item(durable.id) ?? durable).body },
            set: { reopened.replacePlainText($0, for: durable.id) }),
          query: "", focusTitle: {}))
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

    // 12. Attachment metadata reconciliation on unchanged body/runs/embeds fast path.
    do {
      let win = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: width, height: viewportHeight),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
      let tv = NativeTextSystem.makeEditor()
      tv.frame = NSRect(x: 0, y: 0, width: width, height: viewportHeight)
      tv.isEditable = true
      tv.textContainer?.widthTracksTextView = true
      win.contentView = tv
      var currentMeta = HaruEmbedDescriptor(
        embedID: "att-1", mediaKey: "key-1", title: "old.png", subtitle: "100 B",
        transcript: nil, displayFraction: 1.0, aspectRatio: 1.0, isUnavailable: true)
      tv.describeAttachment = { id in id == "att-1" ? currentMeta : nil }
      tv.makeAttachment = { id in
        guard id == "att-1" else { return nil }
        let att = HaruEmbedAttachment(
          embedID: id, mediaKey: currentMeta.mediaKey, title: currentMeta.title,
          subtitle: currentMeta.subtitle ?? "", kindRaw: "image",
          aspectRatio: currentMeta.aspectRatio, transcript: currentMeta.transcript)
        att.displayFraction = currentMeta.displayFraction
        att.isUnavailable = currentMeta.isUnavailable
        return att
      }
      let docBody = "Before\n\u{fffc}\nAfter"
      let docEmbeds = [DocumentEmbed(offset: 7, id: "att-1")]
      tv.loadRich(docBody, runs: [], embeds: docEmbeds, revision: 1)
      tv.notePublishedDocument(body: docBody, runs: [], embeds: docEmbeds)
      tv.notePublishedRevision(1, durableRevision: 1)
      let initial = tv.textStorage?.attribute(.attachment, at: 7, effectiveRange: nil) as? HaruEmbedAttachment

      // Unavailable -> available + cropped/replaced media key, aspect ratio, subtitle & displayFraction
      currentMeta = HaruEmbedDescriptor(
        embedID: "att-1", mediaKey: "key-2", title: "cropped.png", subtitle: "42 B",
        transcript: "caption", displayFraction: 0.5, aspectRatio: 2.0, isUnavailable: false)
      tv.loadRich(docBody, runs: [], embeds: docEmbeds, revision: 2)
      let updated = tv.textStorage?.attribute(.attachment, at: 7, effectiveRange: nil) as? HaruEmbedAttachment

      // Same revision, same body/runs/embeds, only displayFraction changes externally
      currentMeta = HaruEmbedDescriptor(
        embedID: "att-1", mediaKey: "key-2", title: "cropped.png", subtitle: "42 B",
        transcript: "caption", displayFraction: 0.75, aspectRatio: 2.0, isUnavailable: false)
      tv.loadRich(docBody, runs: [], embeds: docEmbeds, revision: 2)
      let resized = tv.textStorage?.attribute(.attachment, at: 7, effectiveRange: nil) as? HaruEmbedAttachment

      // Available -> unavailable transition
      currentMeta = HaruEmbedDescriptor(
        embedID: "att-1", mediaKey: "key-2", title: "cropped.png", subtitle: "42 B",
        transcript: "caption", displayFraction: 0.75, aspectRatio: 2.0, isUnavailable: true)
      tv.loadRich(docBody, runs: [], embeds: docEmbeds, revision: 3)
      let unavailableAgain = tv.textStorage?.attribute(.attachment, at: 7, effectiveRange: nil) as? HaruEmbedAttachment

      let metaOK =
        initial?.isUnavailable == true
        && updated?.isUnavailable == false
        && updated?.mediaKey == "key-2"
        && updated?.title == "cropped.png"
        && updated?.subtitle == "42 B"
        && updated?.transcript == "caption"
        && updated?.displayFraction == 0.5
        && updated?.aspectRatio == 2.0
        && resized?.displayFraction == 0.75
        && unavailableAgain?.isUnavailable == true
      assertions.append([
        "name": "acceptance.attachmentMetadataReconcilesWithoutTextChange",
        "pass": metaOK,
        "detail": "initUnavail=\(initial?.isUnavailable ?? false) updatedKey=\(updated?.mediaKey ?? "nil") frac=\(updated?.displayFraction ?? -1) aspect=\(updated?.aspectRatio ?? -1) resizedFrac=\(resized?.displayFraction ?? -1) unavailAgain=\(unavailableAgain?.isUnavailable ?? false)",
      ])
      win.orderOut(nil)
    }

    // 13. Revision enforcement: reject stale older revisions and stale coalesced same-revision snapshots.
    do {
      let tv = NativeTextSystem.makeEditor()
      tv.isEditable = true
      tv.loadRich("base", runs: [], embeds: [], revision: 10, durableRevision: 10)
      tv.bumpDocumentRevision()
      tv.string = "edit-1"
      tv.notePublishedDocument(body: "edit-1", runs: [], embeds: [], generation: tv.documentRevision)
      tv.notePublishedRevision(11, durableRevision: 10)
      // Simulate coalesced edit sharing revision 11.
      tv.bumpDocumentRevision()
      tv.string = "edit-2"
      tv.notePublishedDocument(body: "edit-2", runs: [], embeds: [], generation: tv.documentRevision)
      tv.notePublishedRevision(11, durableRevision: 10)
      let genBeforeStale = tv.documentRevision
      HaruEditorStats.shared.reset()
      let rejectedOlder = !tv.loadRich("base", runs: [], embeds: [], revision: 10, durableRevision: 10)
      let bodyAfterOlder = tv.string
      let rejectedCoalesced = !tv.loadRich("edit-1", runs: [], embeds: [], revision: 11, durableRevision: 10)
      let bodyAfterCoalesced = tv.string
      let genAfterStale = tv.documentRevision
      let acceptedNewer = tv.loadRich("remote-3", runs: [], embeds: [], revision: 12, durableRevision: 12)
      let bodyAfterNewer = tv.string
      let rejectedCount = HaruEditorStats.shared.snapshot().counters["loadRich.staleRevisionRejected"] ?? 0
      let revOK =
        rejectedOlder && bodyAfterOlder == "edit-2"
        && rejectedCoalesced && bodyAfterCoalesced == "edit-2"
        && genBeforeStale == genAfterStale
        && acceptedNewer && bodyAfterNewer == "remote-3"
        && rejectedCount == 2
      assertions.append([
        "name": "acceptance.revisionRejectsStaleAndCoalescedSnapshots",
        "pass": revOK,
        "detail": "rejectedOlder=\(rejectedOlder) rejectedCoalesced=\(rejectedCoalesced) genUnchanged=\(genBeforeStale == genAfterStale) acceptedNewer=\(acceptedNewer) rejectedCount=\(rejectedCount)",
      ])
    }

    // 14. Actual rendered caret geometry & typing font normalization across heading -> body -> empty line.
    do {
      let win = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: width, height: viewportHeight),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
      let tv = NativeTextSystem.makeEditor()
      tv.frame = NSRect(x: 0, y: 0, width: width, height: viewportHeight)
      tv.isEditable = true
      tv.baseFont = HaruDocumentTypography.bodyFont()
      tv.textContainer?.widthTracksTextView = true
      win.contentView = tv
      win.makeKeyAndOrderFront(nil)
      win.makeFirstResponder(tv)
      let headingRuns = [RichRun(kind: "heading", start: 0, length: 7, value: "1")]
      tv.loadRich("Heading\nBody\n\nAfter", runs: headingRuns, embeds: [], revision: 1)
      pump(0.03)
      // Place caret inside heading, then jump to populated body and empty body line.
      tv.setSelectedRange(NSRange(location: 2, length: 0))
      let headingFontSize = (tv.typingAttributes[.font] as? NSFont)?.pointSize ?? 0
      tv.setSelectedRange(NSRange(location: 10, length: 0))
      let bodyFont = tv.typingAttributes[.font] as? NSFont
      let bodyIsNormalized =
        bodyFont != nil
        && abs((bodyFont?.pointSize ?? 0) - HaruDocumentTypography.bodySize) < 0.25
        && bodyFont?.fontDescriptor.symbolicTraits.contains(.monoSpace) == false
      // Test moving directly from heading while artificially holding a heading font into body text.
      tv.typingAttributes[.font] = HaruDocumentTypography.headingFont(level: 1, base: HaruDocumentTypography.bodyFont())
      tv.sanitizeTypingAttributes()
      let sanitizedBodyFont = tv.typingAttributes[.font] as? NSFont
      let headingLeakStripped =
        abs((sanitizedBodyFont?.pointSize ?? 0) - HaruDocumentTypography.bodySize) < 0.25
      // Test empty line caret geometry vs populated body caret geometry via TextKit 2.
      tv.setSelectedRange(NSRange(location: 13, length: 0)) // empty paragraph "\n" between Body and After
      let emptyFont = tv.typingAttributes[.font] as? NSFont
      func caretRect(at location: Int) -> NSRect? {
        guard let layout = tv.textLayoutManager,
          let content = layout.textContentManager,
          let loc = content.location(content.documentRange.location, offsetBy: location),
          let range = NSTextRange(location: loc, end: loc)
        else { return nil }
        layout.ensureLayout(for: range)
        var rect: NSRect?
        layout.enumerateTextSegments(in: range, type: .selection, options: .rangeNotRequired) { _, seg, _, _ in
          rect = seg
          return false
        }
        return rect
      }
      let populatedRect = caretRect(at: 10)
      let emptyRect = caretRect(at: 13)
      let caretGeometryMatches: Bool = {
        guard let p = populatedRect, let e = emptyRect else { return false }
        return p.height > 10 && e.height > 10 && abs(p.height - e.height) < 1.5
      }()
      let typographyOK =
        headingFontSize > HaruDocumentTypography.bodySize
        && bodyIsNormalized
        && headingLeakStripped
        && abs((emptyFont?.pointSize ?? 0) - HaruDocumentTypography.bodySize) < 0.25
        && caretGeometryMatches
      assertions.append([
        "name": "acceptance.bodyFontNormalizedAndCaretGeometryMatches",
        "pass": typographyOK,
        "detail": "headingPt=\(headingFontSize) bodyPt=\(bodyFont?.pointSize ?? 0) sanitizedPt=\(sanitizedBodyFont?.pointSize ?? 0) emptyPt=\(emptyFont?.pointSize ?? 0) populatedCaretH=\(populatedRect?.height ?? -1) emptyCaretH=\(emptyRect?.height ?? -1)",
      ])
      win.orderOut(nil)
    }

    // 15. Native caret lifecycle across real Return/Backspace/Undo/IME/Image/Scroll/Blink cycles.
    do {
      let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("haru-caret-lifecycle-\(UUID().uuidString)")
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: dir) }
      setenv("HARU_TEST_DIR", dir.path, 1)
      let caretLib = TaskList()
      var waited = 0.0
      while !caretLib.ready, waited < 2.0 {
        pump(0.01)
        waited += 0.01
      }
      let task = Todo(title: "Caret lifecycle task")
      caretLib.save(task)
      let row = caretLib.item(task.id) ?? task

      let win = NSWindow(
        contentRect: NSRect(x: 80, y: 80, width: width, height: viewportHeight),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
      let host = NSHostingView(
        rootView: ScrollView {
          TaskDetails(
            w: caretLib, row: row,
            text: .init(
              get: { (caretLib.item(row.id) ?? row).body },
              set: { caretLib.replacePlainText($0, for: row.id) }),
            query: "", focusTitle: {})
        })
      host.frame = NSRect(x: 0, y: 0, width: width, height: viewportHeight)
      win.contentView = host
      win.makeKeyAndOrderFront(nil)
      pump(0.06)

      if let tv = findListTextView(in: host) {
        win.makeFirstResponder(tv)
        pump(0.04)

        // Verify native drawInsertionPoint and visibleRect are NOT overridden.
        let nativeDrawIP =
          ListTextView.instanceMethod(for: #selector(NSTextView.drawInsertionPoint(in:color:turnedOn:)))
          == NSTextView.instanceMethod(for: #selector(NSTextView.drawInsertionPoint(in:color:turnedOn:)))
        let nativeVisibleRect =
          ListTextView.instanceMethod(for: #selector(getter: NSView.visibleRect))
          == NSTextView.instanceMethod(for: #selector(getter: NSView.visibleRect))
        let hasCaretColor = (tv.insertionPointColor?.usingColorSpace(.sRGB)?.alphaComponent ?? 0) > 0.5

        func sendKey(_ chars: String, keyCode: UInt16) {
          let ev = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: win.windowNumber, context: nil,
            characters: chars, charactersIgnoringModifiers: chars,
            isARepeat: false, keyCode: keyCode)!
          tv.keyDown(with: ev)
          pump(0.03)
        }
        func checkCaret(_ label: String) -> (ok: Bool, rect: NSRect, detail: String) {
          let sel = tv.selectedRange()
          let rect = tv.caretSelectionRect(for: sel) ?? .null
          let hitRect = NSRect(x: rect.minX, y: rect.minY, width: max(1, rect.width), height: rect.height)
          let inBounds = !rect.isNull && rect.height > 10 && tv.bounds.intersects(hitRect)
          let inVis = !rect.isNull && rect.height > 10 && tv.visibleRect.intersects(hitRect)
          let ok =
            win.firstResponder === tv
            && sel.length == 0
            && tv.shouldDrawInsertionPoint
            && inBounds
            && inVis
          return (
            ok, rect,
            "\(label): fr=\(win.firstResponder === tv) sel=\(sel) draw=\(tv.shouldDrawInsertionPoint) inBounds=\(inBounds) inVis=\(inVis) rect=\(NSStringFromRect(rect)) bounds=\(NSStringFromRect(tv.bounds)) vis=\(NSStringFromRect(tv.visibleRect))"
          )
        }

        // a) Return on empty document
        let c0 = checkCaret("empty")
        sendKey("\r", keyCode: 36)
        let c1 = checkCaret("empty-ret1")
        sendKey("\r", keyCode: 36)
        let c2 = checkCaret("empty-ret2")
        let emptyReturnOK = c0.ok && c1.ok && c2.ok && c1.rect.minY > c0.rect.minY && c2.rect.minY > c1.rect.minY

        // b) Type paragraph + Return once, twice, and 14 more times (exceeding viewportHeight)
        for ch in "Hello" { sendKey(String(ch), keyCode: 0) }
        let cHello = checkCaret("after-Hello")
        sendKey("\r", keyCode: 36)
        let cRet1 = checkCaret("Hello-ret1")
        sendKey("\r", keyCode: 36)
        let cRet2 = checkCaret("Hello-ret2")
        var prevY = cRet2.rect.minY
        var allTenOK = cHello.ok && cRet1.ok && cRet2.ok
          && cRet1.rect.minY > cHello.rect.minY && cRet2.rect.minY > cRet1.rect.minY
        var tenRetFail = allTenOK ? "" : "init:[\(cHello.detail) | \(cRet1.detail) | \(cRet2.detail)]"
        for step in 3...16 {
          sendKey("\r", keyCode: 36)
          let c = checkCaret("Hello-ret\(step)")
          if !c.ok || c.rect.minY <= prevY || abs(c.rect.height - cHello.rect.height) > 2.0 {
            allTenOK = false
            if tenRetFail.isEmpty { tenRetFail = "step\(step) prevY=\(prevY) helloH=\(cHello.rect.height) [\(c.detail)]" }
          }
          prevY = c.rect.minY
        }

        // c) Return between paragraphs
        tv.setSelectedRange(NSRange(location: 4, length: 0))
        pump(0.02)
        sendKey("\r", keyCode: 36)
        let cBetween = checkCaret("between-paragraphs")

        // d) Backspace across blank lines
        tv.setSelectedRange(NSRange(location: tv.string.utf16.count, length: 0))
        pump(0.02)
        var backspaceOK = true
        for step in 1...4 {
          sendKey("\u{7F}", keyCode: 51)
          let c = checkCaret("backspace-\(step)")
          if !c.ok { backspaceOK = false }
        }

        // e) Undo / Redo newline insertion
        tv.undoManager?.undo()
        pump(0.03)
        let cUndo = checkCaret("after-undo")
        tv.undoManager?.redo()
        pump(0.03)
        let cRedo = checkCaret("after-redo")
        let undoRedoOK = cUndo.ok && cRedo.ok

        // f) Korean IME composition and commit
        tv.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        tv.setMarkedText("하", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        tv.insertText("한", replacementRange: NSRange(location: NSNotFound, length: 0))
        pump(0.03)
        let cIME = checkCaret("after-korean-ime")

        // g) Return after image paste
        let pngData = makeTestPNG()
        let board = tv.editorBoard
        board.clearContents()
        board.setData(pngData, forType: .png)
        tv.paste(nil)
        pump(0.04)
        sendKey("\r", keyCode: 36)
        let cAfterImg = checkCaret("after-image-return")
        let imgReturnClean = cAfterImg.ok
          && tv.typingAttributes[.attachment] == nil
          && abs(((tv.typingAttributes[.font] as? NSFont)?.pointSize ?? 0) - HaruDocumentTypography.bodySize) < 0.25

        // h) Idle across multiple blink cycles (1.2s) + resize
        var blinkStable = true
        var blinkFail = ""
        for _ in 0..<6 {
          pump(0.2)
          let c = checkCaret("blink-idle")
          if !c.ok { blinkStable = false; if blinkFail.isEmpty { blinkFail = c.detail } }
        }
        win.setContentSize(NSSize(width: width - 80, height: viewportHeight - 60))
        pump(0.05)
        let cResize = checkCaret("after-resize")

        let allCaretOK =
          nativeDrawIP && nativeVisibleRect && hasCaretColor
          && emptyReturnOK && allTenOK && cBetween.ok
          && backspaceOK && undoRedoOK && cIME.ok && imgReturnClean
          && blinkStable && cResize.ok
        var failDetails: [String] = []
        if !allTenOK { failDetails.append("tenRet=[\(tenRetFail)]") }
        if !undoRedoOK { failDetails.append("undo=[\(cUndo.detail)] redo=[\(cRedo.detail)]") }
        if !imgReturnClean { failDetails.append("img=[\(cAfterImg.detail)] att=\(tv.typingAttributes[.attachment] != nil) pt=\((tv.typingAttributes[.font] as? NSFont)?.pointSize ?? -1)") }
        if !blinkStable { failDetails.append("blink=[\(blinkFail)]") }
        if !cResize.ok { failDetails.append("resize=[\(cResize.detail)]") }
        assertions.append([
          "name": "acceptance.nativeCaretLifecycleAndReturnVisibility",
          "pass": allCaretOK,
          "detail": "nativeDraw=\(nativeDrawIP) nativeVis=\(nativeVisibleRect) color=\(hasCaretColor) emptyRet=\(emptyReturnOK) tenRet=\(allTenOK) between=\(cBetween.ok) backspace=\(backspaceOK) undoRedo=\(undoRedoOK) ime=\(cIME.ok) imgRet=\(imgReturnClean) blinkIdle=\(blinkStable) resize=\(cResize.ok) " + failDetails.joined(separator: " | "),
        ])
      } else {
        assertions.append([
          "name": "acceptance.nativeCaretLifecycleAndReturnVisibility",
          "pass": false,
          "detail": "ListTextView not found",
        ])
      }
      win.orderOut(nil)
    }
  }

  @MainActor static func runSemanticBlocks(assertions: inout [[String: Any]]) {
    var trials = 0, mismatches = 0
    for old in ["", "a\n\nb\n", "a\nb\nc", "가\n🌱x\nz\n", "A\r\nB\r\n", "hello\nhello\nhello", "x\n\n\n\n"] {
      let n = old.utf16.count
      let original = SemanticBlocks(body: old,
        runs: n > 0 ? [RichRun(kind: "bold", start: 0, length: n, value: "1")] : [],
        embeds: [], previous: nil, edit: nil)
      for a in 0...n {
        for b in a...n {
          let removed = NSRange(location: a, length: b - a)
          guard let range = Range(removed, in: old) else { continue }
          for part in ["", "\n", "\n\n", "ㅎ", "🌱\n한", "X\nY\nZ", "\r\n", "e\u{301}"] {
            let next = old.replacingCharacters(in: range, with: part)
            let length = part.utf16.count
            let splice = EditorPositionMap(removed: removed, insertedLength: length)
            let inserted = length == 0 ? [] : [RichRun(kind: "italic", start: a, length: length, value: "1")]
            let marks = RichDocument.spliceRuns(original.runs, replacing: removed, newLength: length, with: inserted)!
            let local = SemanticBlocks(body: next, runs: marks, embeds: [], previous: original, edit: splice)
            let full = SemanticBlocks(body: next, runs: marks, embeds: [], previous: nil, edit: nil)
            trials += 1
            if local.blocks.map(\.marks) != full.blocks.map(\.marks)
              || local.blocks.map(\.text) != full.blocks.map(\.text)
              || Set(local.blocks.map(\.id)).count != full.blocks.count { mismatches += 1 }
          }
        }
      }
    }
    assertions.append(["name": "semantic.incrementalVersusRebuild",
      "pass": trials == 2464 && mismatches == 0, "detail": "trials=\(trials) mismatches=\(mismatches)"])
    let media = HaruEmbedAttachment(embedID: "image", title: "sample.png", kindRaw: "image")
    let cases = [("", 0, "\u{fffc}\n", 2), ("a\nb", 1, "a\n\u{fffc}\nb", 4),
                 ("🌱b", 2, "🌱\n\u{fffc}\nb", 5)]
    let matches = cases.allSatisfy { text, offset, expected, caret in
      let storage = NSMutableAttributedString(string: text)
      let selection = NSRange(location: offset, length: 0)
      guard let patch = EditorReplacement.embed(media, in: storage, selection: selection, attributes: [:]),
        patch.valid(in: storage) else { return false }
      let inverse = patch.inverse(in: storage, restoring: selection)
      storage.replaceCharacters(in: patch.range, with: patch.content)
      guard storage.string == expected, patch.selection.location == caret, inverse.valid(in: storage) else { return false }
      storage.replaceCharacters(in: inverse.range, with: inverse.content)
      return storage.string == text && inverse.selection == selection
    }
    assertions.append(["name": "semantic.mediaInsertionAndInverse", "pass": matches, "detail": "cases=\(cases.count)"])
    let samples = [("A", "A\u{301}"), ("가", "\u{1100}\u{1161}"), ("👩‍💻", "👩‍🚀"),
                   ("", "x"), ("👍🏽", ""), ("\r\n", "\n")]
    let preserved = samples.allSatisfy { old, new in
      let prefix = "🌱 "
      let tail = " link \u{fffc}\n"
      guard let change = Writing.commandChange(from: prefix + old + tail, to: prefix + new + tail)
      else { return false }
      return change.range == NSRange(location: prefix.utf16.count, length: old.utf16.count)
        && change.replacement.utf8.elementsEqual(new.utf8)
    }
    assertions.append(["name": "semantic.commandPreservesUnchangedSuffix",
      "pass": preserved, "detail": "cases=\(samples.count)"])
    // Compare incremental marks against native storage, including a mark
    // that crosses both edit boundaries and a replacement that joins it.
    let marked = NSMutableAttributedString(string: "abcdefgh")
    marked.addAttribute(RichRun.key("bold"), value: "1", range: NSRange(location: 1, length: 6))
    marked.addAttribute(RichRun.key("italic"), value: "1", range: NSRange(location: 0, length: 4))
    marked.addAttribute(RichRun.key("underline"), value: "1", range: NSRange(location: 4, length: 4))
    let originalMarks = RichDocument.runs(in: marked)
    var spliceFailures = 0
    for start in 0...marked.length {
      for end in start...marked.length {
        for word in ["", "한", "🌱abc"] {
          let part = NSMutableAttributedString(string: word)
          if part.length > 0 {
            part.addAttribute(RichRun.key("bold"), value: "1", range: NSRange(location: 0, length: part.length))
          }
          let changed = NSMutableAttributedString(attributedString: marked)
          let removed = NSRange(location: start, length: end - start)
          changed.replaceCharacters(in: removed, with: part)
          let inserted = RichDocument.runs(in: changed, range: NSRange(location: start, length: part.length))
          let spliced = RichDocument.spliceRuns(originalMarks, replacing: removed, newLength: part.length, with: inserted)
          if spliced != RichDocument.runs(in: changed) { spliceFailures += 1 }
        }
      }
    }
    assertions.append(["name": "semantic.spliceMatchesNativeStorage", "pass": spliceFailures == 0,
      "detail": "135 cases, failures=\(spliceFailures)"])
    // Two adjacent copies of one diagram remain independent through both
    // native attribute extraction and an incremental insertion.
    let source = "\"graph TD\""
    let pair = [RichRun(kind: "fence", start: 0, length: 2, value: "mermaid"),
      RichRun(kind: "payload", start: 0, length: 1, value: source),
      RichRun(kind: "payload", start: 1, length: 1, value: source)]
    let diagram = RichDocument(body: "\u{fffc}\u{fffc}", runs: pair, embeds: [], renderObjects: false).attributed()
    let first = RichDocument.runs(in: diagram, range: NSRange(location: 0, length: 1))
    let second = RichDocument.runs(in: diagram, range: NSRange(location: 1, length: 1))
    let splice = RichDocument.spliceRuns(first, replacing: NSRange(location: 1, length: 0),
      newLength: 1, with: second)
    let full = RichDocument.runs(in: diagram)
    assertions.append(["name": "semantic.adjacentIdenticalObjects",
      "pass": full == pair && splice == pair, "detail": "full=\(full.count) splice=\(splice?.count ?? 0)"])
    // Cover equal starts, nesting, crossing endpoints, and runs that rewind
    // across multiple blocks. Compare exact UTF-16 ranges after decoding.
    let text = "Before\nHeading\nIn particular 🌱\nㅎㅎㅎㅎㅎ\nAfter"
    let ns = text as NSString
    var failures = 0
    for outer in ["\nIn particular 🌱\nㅎㅎ", "Heading\nIn particular 🌱", text] {
      for inner in ["Heading", "In", "particular 🌱", "\nIn particular 🌱\nㅎㅎ", "ㅎㅎㅎㅎㅎ", "After"] {
        for kind in ["code", "italic", "url", "highlight", "underline", "strike", "heading", "quote"] {
          let marks = [("bold", outer), (kind, inner)].map { name, substring in
            let range = ns.range(of: substring)
            return RichRun(kind: name, start: range.location, length: range.length, value: "1")
          }
          let blocks = SemanticBlocks(body: text, runs: marks, embeds: [], previous: nil, edit: nil)
          let data = try? JSONEncoder().encode(blocks)
          let decoded = data.flatMap { try? JSONDecoder().decode(SemanticBlocks.self, from: $0) }
          if decoded?.runs != marks { failures += 1 }
        }
      }
    }
    assertions.append(["name": "semantic.overlappingMarksRoundTrip", "pass": failures == 0,
      "detail": "failures=\(failures)"])
    let doc = RichDocument(body: "# 🌱\n\n| A | B |\n| --- | --- |\n| **bold** | 한글 |\n\nEnd", runs: nil, embeds: [])
    let original = SemanticBlocks(body: doc.body, runs: doc.runs, embeds: [], previous: nil, edit: nil)
    let inserted = "intro\n"
    let shifted = doc.runs.map { r in
      RichRun(kind: r.kind, start: r.start + inserted.utf16.count, length: r.length, value: r.value)
    }
    let next = SemanticBlocks(body: inserted + doc.body, runs: shifted, embeds: [], previous: original,
      edit: EditorPositionMap(removed: NSRange(location: 0, length: 0), insertedLength: inserted.utf16.count))
    let object = original.blocks.flatMap(\.objects).first
    let encoded = try? JSONEncoder().encode(next)
    let reopened = encoded.flatMap { try? JSONDecoder().decode(SemanticBlocks.self, from: $0) }
    let cell = object?.table?.rows.first?.cells.first
    let valid = original.blocks.first?.kind == .heading && original.blocks.first?.marks.first?.length == 2
      && cell?.text == "bold" && cell?.runs.first?.kind == "bold" && cell?.runs.first?.start == 0
      && reopened?.blocks.dropFirst().map(\.id) == original.blocks.map(\.id)
      && reopened?.blocks.flatMap(\.objects).first?.id == object?.id && reopened?.runs == shifted
    assertions.append(["name": "semantic.typedTableLocalMarksAndStableIDs", "pass": valid,
      "detail": "blocks=\(original.blocks.count) cell=\(String(describing: cell))"])
  }

  // MARK: - Entry point

  @MainActor private final class ResizeProbe: NSObject {
    let host = makeHost(largeDocument())
    var timestamps = [CFTimeInterval]()

    @objc func resize(_ link: CADisplayLink) {
      let frame = timestamps.count
      timestamps.append(link.timestamp)
      let width = EditorBenchmark.width - CGFloat(abs(frame % 100 - 50) * 3)
      host.resize(to: width, includingWindow: true)
      host.view.displayIfNeeded()
    }

    func run() {
      host.window.center()
      host.window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      defer { host.window.orderOut(nil) }
      let maximum = host.window.screen?.maximumFramesPerSecond ?? 60
      for hz in [60, 120] where hz <= maximum {
        timestamps.removeAll()
        let link = host.view.displayLink(target: self, selector: #selector(resize(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: Float(hz), maximum: Float(hz), preferred: Float(hz))
        link.add(to: .main, forMode: .common)
        let deadline = Date().addingTimeInterval(8)
        while timestamps.count < 211 && Date() < deadline {
          RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        link.invalidate()
        precondition(timestamps.count >= 211, "No active display link")
        let samples = zip(timestamps.dropFirst(11), timestamps.dropFirst(10)).map { ($0 - $1) * 1000 }
        print("requestedHz", hz, "maximumHz", maximum, "samples", samples.count,
          "intervalP95Ms", percentile(samples, 0.95), "lateIntervals", samples.filter { $0 > 1500 / Double(hz) }.count)
      }
    }
  }

  static func mediaFixtures(_ arguments: [String]) -> [(String, Data)] {
    var media = [("photo.png", makeTestPNG(width: 1600, height: 900))]
    if let i = arguments.firstIndex(of: "--media-dir"), i + 1 < arguments.count {
      for name in ["test.mp4", "test.m4a"] {
        let url = URL(fileURLWithPath: arguments[i + 1]).appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
          print("Missing or empty media fixture", url.path)
          exit(2)
        }
        media.append((name, data))
      }
    }
    return media
  }

  static func makeTaskHost(_ doc: Document) -> Host {
    let library = TaskList()
    let deadline = Date().addingTimeInterval(5)
    while !library.ready && Date() < deadline { pump(0.01) }
    precondition(library.ready)
    var row = Todo(title: "Editor scroll audit")
    row.body = doc.body
    row.embeds = doc.embeds
    try! row.setSemanticRuns(doc.runs ?? [])
    library.save(row)
    if CommandLine.arguments.contains("--large-library") {
      // Keep background tasks in memory. Only the edited task is persisted.
      let others = (0..<1500).map { i in Todo(title: "Background task \(i)") }
      library.items = others + library.items
      var linked = row
      linked.body = "See [one](\(others[18].referenceText)#section) and \(others[2].referenceText)."
      precondition(library.inspectorConnections(for: linked).map(\.id) == [others[2].id, others[18].id])
      precondition(library.inspectorConnections(for: row).isEmpty)
    }
    library.selected = row.id
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1250, height: 760),
      styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.titlebarAppearsTransparent = true
    window.isReleasedWhenClosed = false
    let root = taskDesktop(library)
    window.contentView = root
    window.center()
    window.makeKeyAndOrderFront(nil)
    pump(0.5)
    func editor(_ parent: NSView) -> ListTextView? {
      if let view = parent as? ListTextView, view.string.utf16.count > 1000 { return view }
      for child in parent.subviews {
        if let found = editor(child) { return found }
      }
      return nil
    }
    guard let view = editor(root),
      let scroll = HaruDocumentScrollCoordinator.parentDocumentScrollView(for: view),
      let document = scroll.documentView, document !== view else { fatalError("Missing outer task scroll view") }
    window.makeFirstResponder(view)
    if CommandLine.arguments.contains("--rich-blocks") {
      view.setSelectedRange(NSRange(location: 0, length: 0))
      if CommandLine.arguments.contains("--media-dir") && !CommandLine.arguments.contains("--operation-audit") {
        for (name, data) in mediaFixtures(CommandLine.arguments) { view.attach?(data, name) }
      } else {
        view.attach?(makeTestPNG(width: 640, height: 360), "Scroll audit.png")
      }
      pump(0.4)
      precondition(!view.currentEmbeds().isEmpty, "Image fixture missing")
    }
    let rect = view.convert(view.bounds, to: root)
    precondition(library.rightSidebarVisible && rect.minX >= 175 && root.bounds.width - rect.maxX >= 290,
      "Expected navigation and inspector around editor \(rect) inside \(root.bounds)")
    return Host(window: window, scroll: scroll, view: view, contentHeight: document.frame.height, verifySaved: {
      library.flushDocumentWrites()
      let reopened = TaskList()
      let timeout = Date().addingTimeInterval(5)
      while !reopened.ready && Date() < timeout { pump(0.01) }
      guard let saved = reopened.item(row.id), let current = library.item(row.id) else { return false }
      return library.lastWriteFailure == nil && !library.hasDrafts
        && saved.body.utf8.elementsEqual(HaruBlockSentinel.logicalString(of: view.textStorage!).utf8)
        && saved.richRuns == current.richRuns && saved.embeds == current.embeds && saved.attachments == current.attachments
    }, diagnostics: {
      "editable=\(view.isEditable) projectionFailure=\(view.projection.failureReason ?? "none") " +
        "sessionRevision=\(view.projection.session.revision) projectedRevision=\(String(describing: view.projection.session.projectedRevision)) " +
        "libraryError=\(library.error ?? "none") writeFailure=\(library.lastWriteFailure?.underlyingError ?? "none")"
    })
  }

  /// Drive the entire clip view through repeated reversals. A timer on slower
  /// screens exercises the work budget only, never display delivery.
  @MainActor private final class ScrollProbe: NSObject {
    let host: Host
    let hz: Int
    let step: CGFloat
    let count: Int
    var direction: CGFloat = 1
    var turns = 0
    var stalls = 0
    var emptyFrames = 0
    var work = [Double]()
    var ticks = [Double]()
    var previousTick: Double?

    let middle = CommandLine.arguments.contains("--middle-audit")
    let editing = CommandLine.arguments.contains("--edit-audit") || CommandLine.arguments.contains("--middle-audit")
    var previousKnob: CGFloat?
    var previousOffset: CGFloat?
    var previousHeight: CGFloat?
    var knobReversals = 0, knobSamples = 0, resizes = 0
    var maxKnobError: CGFloat = 0
    var maxHeightChange: CGFloat = 0
    var maxTypingDrift: CGFloat = 0
    var firstDrift: [String: Any] = [:]
    var previousSelection = NSRange(location: NSNotFound, length: 0)
    var typed = 0

    func middleEdit(_ index: Int) -> String {
      let view = host.view
      if index == 0 {
        direction = 1
        view.setSelectedRange(NSRange(location: anchor + typed, length: 0))
        view.scrollRangeToVisible(view.selectedRange())
        if let rect = view.caretSelectionRect(for: view.selectedRange()) {
          let clip = host.scroll.contentView
          var bounds = clip.bounds
          bounds.origin.y = view.convert(rect, to: host.scroll.documentView).midY - bounds.height / 2
          clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
          host.scroll.reflectScrolledClipView(clip)
        }
        return "returnToMiddle"
      }
      let ime = (work.count / (2 * hz)).isMultiple(of: 2)
      let end = NSRange(location: NSNotFound, length: 0)
      if ime {
        view.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0), replacementRange: end)
        if !view.hasMarkedText() { failures.append("missing composition") }
      }
      view.insertText("ㅎ", replacementRange: end)
      typed += 1
      if view.hasMarkedText() || view.selectedRange() != NSRange(location: anchor + typed, length: 0) {
        failures.append("unexpected caret")
      }
      return ime ? "markedHangulCommit" : "directHangul"
    }

    func sampleScroller(editingFrame: Bool, reset: Bool, operation: String?, beforeEdit: CGFloat, afterEdit: CGFloat, afterLayout: CGFloat) {
      let clip = host.scroll.contentView
      guard let bar = host.scroll.verticalScroller, let document = host.scroll.documentView else { return }
      let knob = bar.rect(for: .knob), slot = bar.rect(for: .knobSlot)
      let height = document.frame.height, offset = clip.bounds.minY
      guard knob.height > 0, slot.height > knob.height else { return }
      let position = bar.isFlipped ? knob.minY : -knob.maxY
      knobSamples += 1
      if !reset, let prior = previousKnob, let old = previousOffset, let last = previousHeight {
        if abs(height - last) > 0.5 { resizes += 1 }
        maxHeightChange = max(maxHeightChange, abs(height - last))
        let expected = (offset - old) * (slot.height - knob.height) / max(1, last - clip.bounds.height)
        let delta = position - prior
        if !editingFrame && delta * expected < 0 && abs(delta) >= 0.5 { knobReversals += 1 }
        maxKnobError = max(maxKnobError, abs(delta - expected))
        if middle && editingFrame {
          maxTypingDrift = max(maxTypingDrift, abs(offset - old))
          if abs(offset - old) > 1 && firstDrift.isEmpty {
            firstDrift = [
              "frame": work.count, "phase": work.count % (2 * hz), "operation": operation ?? "idle",
              "previousY": old, "beforeEditY": beforeEdit, "afterEditY": afterEdit,
              "afterLayoutY": afterLayout, "afterDisplayY": offset,
              "previousHeight": last, "height": height,
              "previousSelection": NSStringFromRange(previousSelection),
              "selection": NSStringFromRange(host.view.selectedRange()),
            ]
          }
        }
      }
      if middle { previousSelection = host.view.selectedRange() }
      previousKnob = position
      previousOffset = offset
      previousHeight = height
    }
    var operations = [String: [Double]]()
    var failures = [String]()
    var anchor = 0

    // Alternate a second of scrolling with 30 native actions, leaving
    // intervening frames for reconciliation, composition and draft writes.
    func edit(_ i: Int) -> String {
      let view = host.view
      let storage = view.textStorage!
      let end = NSRange(location: NSNotFound, length: 0)
      func select(_ offset: Int, _ length: Int = 0) {
        view.setSelectedRange(NSRange(location: offset, length: length))
      }
      func type(_ value: String) { view.insertText(value, replacementRange: end) }
      func check(_ expected: String, _ label: String) {
        let logicalLen = HaruBlockSentinel.logicalLength(of: storage)
        if logicalLen != anchor + expected.utf16.count ||
          storage.mutableString.substring(with: NSRange(location: min(anchor, logicalLen), length: max(0, logicalLen - min(anchor, logicalLen)))) != expected { failures.append(label) }
      }
      let word = "hello한🌱"
      switch i {
      case 0:
        anchor = HaruBlockSentinel.logicalLength(of: storage)
        select(anchor)
        view.scrollRangeToVisible(view.selectedRange())
        return "jumpToEnd"
      case 1...5:
        type(String(Array("hello")[i - 1]))
        check(String("hello".prefix(i)), "typing")
        return "typing"
      case 6, 7:
        view.setMarkedText(i == 6 ? "ㅎ" : "하", selectedRange: NSRange(location: 1, length: 0), replacementRange: end)
        if !view.hasMarkedText() { failures.append("composition") }
        return "composition"
      case 8:
        type("한")
        check("hello한", "commit")
        return "commit"
      case 9:
        type("🌱")
        check(word, "emoji")
        return "emoji"
      case 10:
        select(anchor, 5)
        if view.selectedRange().length != 5 { failures.append("selection") }
        return "selection"
      case 11:
        view.applyStyle(WritingAction.inline[0])
        if storage.attribute(RichRun.key("bold"), at: anchor, effectiveRange: nil) == nil { failures.append("bold") }
        return "bold"
      case 12:
        select(anchor, 5)
        view.copy(nil)
        return "copy"
      case 13:
        select(storage.length)
        view.breakUndoCoalescing()
        view.paste(nil)
        check(word + "hello", "paste")
        return "paste"
      case 14:
        view.undoManager?.undo()
        check(word, "undo")
        return "undo"
      case 15:
        view.undoManager?.redo()
        check(word + "hello", "redo")
        return "redo"
      case 16:
        select(anchor + word.utf16.count, 5)
        view.cut(nil)
        check(word, "cut")
        return "cut"
      case 17:
        select(anchor + 5, 1)
        type("글")
        check("hello글🌱", "replace")
        return "replace"
      case 18:
        select(storage.length)
        view.deleteBackward(nil)
        check("hello글", "backspace")
        return "backspace"
      case 19:
        view.insertNewline(nil)
        check("hello글\n", "return")
        return "return"
      case 20:
        type("After")
        check("hello글\nAfter", "insert")
        return "insert"
      case 21:
        select(anchor + 7)
        view.executeSlashStyle(.divider, replacing: view.selectedRange())
        if storage.length <= anchor + 12 { failures.append("divider") }
        return "divider"
      case 22:
        select(storage.length - 5)
        view.deleteBackward(nil)
        if view.selectedRange().length == 0 { failures.append("selectDivider") }
        return "selectDivider"
      case 23:
        view.deleteBackward(nil)
        check("hello글\nAfter", "deleteDivider")
        return "deleteDivider"
      case 24:
        select(storage.length)
        view.pasteText("\n\n```swift\nlet x = 42\n```\n\n", from: NSPasteboardItem())
        return "codePaste"
      case 25, 26:
        let line = storage.mutableString.range(of: "let x = 42", options: .backwards)
        guard line.location != NSNotFound, line.location > anchor,
          storage.attribute(RichRun.key("fence"), at: line.location, effectiveRange: nil) != nil else {
          failures.append("codePaste")
          return "codePaste"
        }
        select(line.location)
        let length = storage.length
        if i == 25 { view.insertTab(nil) } else { view.insertBacktab(nil) }
        if storage.length != length + (i == 25 ? 1 : -1) { failures.append("indent") }
        return i == 25 ? "indent" : "outdent"
      case 27:
        select(anchor, storage.length - anchor)
        type("Edited 한글 🌱")
        check("Edited 한글 🌱", "replaceBlock")
        return "replaceBlock"
      case 28:
        view.insertTab(nil)
        check("Edited 한글 🌱", "tab")
        return "tab"
      default:
        view.insertNewline(nil)
        check("Edited 한글 🌱\n", "finish")
        direction = -1
        return "finish"
      }
    }

    init(doc: Document, hz: Int, speed: CGFloat, seconds: Int) {
      host = CommandLine.arguments.contains("--task-window") ? makeTaskHost(doc) : makeHost(doc)
      self.hz = hz
      step = speed / CGFloat(hz)
      count = hz * seconds
    }

    @objc func frame(_ link: CADisplayLink) { advance(link.timestamp) }
    @objc func timedFrame(_ timer: Timer) { advance(CACurrentMediaTime()) }

    func advance(_ timestamp: Double) {
      guard work.count < count else { return }
      if let previousTick { ticks.append((timestamp - previousTick) * 1000) }
      previousTick = timestamp
      let start = nowNanos()
      let clip = host.scroll.contentView
      let beforeEdit = middle ? clip.bounds.minY : 0
      let phase = work.count % (2 * hz)
      let editingFrame = editing && (middle ? phase < hz : phase >= hz)
      var operation: String?
      if editingFrame && phase.isMultiple(of: hz / 30) && failures.isEmpty {
        operation = middle ? middleEdit(phase / (hz / 30)) : edit((phase - hz) / (hz / 30))
      }
      let old = clip.bounds.minY
      if !editingFrame {
        let limit = max(0, (host.scroll.documentView?.frame.height ?? 0) - clip.bounds.height)
        let next = min(limit, max(0, old + direction * step))
        if next == limit || next == 0 {
          direction *= -1
          turns += 1
        }
        clip.scroll(to: NSPoint(x: 0, y: next))
        host.scroll.reflectScrolledClipView(clip)
      }
      host.scroll.layoutSubtreeIfNeeded()
      let afterLayout = middle ? clip.bounds.minY : 0
      host.window.displayIfNeeded()
      sampleScroller(editingFrame: editingFrame, reset: editing && phase == (middle ? 0 : hz),
        operation: operation, beforeEdit: beforeEdit, afterEdit: old, afterLayout: afterLayout)
      if !editingFrame && abs(clip.bounds.minY - old) < 0.5 { stalls += 1 }
      let visible = host.view.visibleRect
      if visible.isEmpty || (host.view.textLayoutManager?.usageBoundsForTextContainer.maxY ?? 0) < visible.minY {
        emptyFrames += 1
      }
      if let operation, ["jumpToEnd", "typing", "insert", "markedHangulCommit"].contains(operation) {
        let view = host.view
        if let caret = view.caretSelectionRect(for: view.selectedRange()),
          !view.visibleRect.insetBy(dx: -1, dy: -1).contains(NSPoint(x: caret.midX, y: caret.midY)) {
          failures.append("offscreen caret after " + operation)
        }
      }
      let elapsed = ms(nowNanos() - start)
      if let operation { operations[operation, default: []].append(elapsed) }
      work.append(elapsed)
    }

    func run() -> [String: Any] {
      host.window.center()
      host.window.makeKeyAndOrderFront(nil)
      defer {
        // Release the SwiftUI graph and observers before the next display-link
        // case. Ordered-out windows still receive library notifications.
        host.window.orderOut(nil)
        host.window.contentView = nil
        host.window.close()
      }
      pump(0.2)
      let maximum = host.window.screen?.maximumFramesPerSecond ?? 60
      let hardware = maximum >= hz
      let budget = 1000 / Double(hz)
      if middle {
        let view = host.view, text = view.textStorage!.mutableString
        let position = NSMaxRange(text.paragraphRange(for: NSRange(location: text.length / 2, length: 0)))
        view.setSelectedRange(NSRange(location: position, length: 0))
        view.insertText("\n\n\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        anchor = view.selectedRange().location - 2
        view.setSelectedRange(NSRange(location: anchor + 1, length: 0))
        view.attach?(makeTestPNG(width: 1200, height: 720), "Middle.png")
        pump(0.4)
      }
      let link = host.view.displayLink(target: self, selector: #selector(frame(_:)))
      let timer = Timer(timeInterval: 1 / Double(hz), target: self,
        selector: #selector(timedFrame(_:)), userInfo: nil, repeats: true)
      HaruEditorStats.shared.reset()
      if hardware {
        let rate = Float(hz)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        link.add(to: .main, forMode: .common)
      } else {
        RunLoop.main.add(timer, forMode: .common)
      }
      let deadline = Date().addingTimeInterval(Double(count) * 2.5 / Double(hz) + 2)
      while work.count < count && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
      }
      link.invalidate()
      timer.invalidate()
      let late = ticks.filter { $0 > 1.5 * budget }.count
      let missed = ticks.reduce(0) { $0 + max(0, Int(($1 / budget).rounded()) - 1) }
      let counters = HaruEditorStats.shared.snapshot().counters
      var measurements = [String: Any]()
      if editing {
        pump(0.3)
        if middle {
          let text = host.view.textStorage!.mutableString
          if anchor + typed > text.length || text.substring(with: NSRange(location: anchor, length: typed)) != String(repeating: "ㅎ", count: typed)
            || !host.view.currentEmbeds().contains(where: { $0.0 == anchor + typed + 1 }) { failures.append("middle content") }
        }
        if host.verifySaved?() != true { failures.append("reopen") }
        if operations.values.reduce(0, { $0 + $1.count }) != count / (2 * hz) * 30 { failures.append("incomplete") }
        for (name, times) in operations {
          measurements[name] = ["samples": times.count, "p50Ms": percentile(times, 0.5),
            "p95Ms": percentile(times, 0.95), "maxMs": times.max() ?? 0, "budget": frameBudget(times)] as [String: Any]
        }
      }
      let scroller: [String: Any] = ["samples": knobSamples, "reversals": knobReversals,
        "maxErrorPt": maxKnobError, "heightChanges": resizes, "maxHeightChangePt": maxHeightChange,
        "maxTypingDriftPt": maxTypingDrift, "firstDrift": firstDrift]
      if middle && (knobSamples == 0 || maxTypingDrift > 1) { failures.append("middle viewport") }
      let passed = knobReversals == 0 && failures.isEmpty && work.count == count && stalls == 0 && emptyFrames == 0 && percentile(work, 0.99) <= budget
        && missed <= count / 100 && (counters["blockBounds.forcedLayouts"] ?? 0) == 0
      return ["scroller": scroller, "operations": measurements, "failures": failures, "editorWidth": host.view.frame.width, "viewportHeight": host.scroll.contentSize.height,
        "documentHeight": host.scroll.documentView?.frame.height ?? 0, "requestedHz": hz, "maximumHz": maximum, "clock": hardware ? "displayLink" : "timer",
        "pointsPerSecond": step * CGFloat(hz), "frames": work.count, "reversals": turns,
        "stationaryFrames": stalls, "emptyFrames": emptyFrames, "workP50Ms": percentile(work, 0.5), "workP95Ms": percentile(work, 0.95),
        "workP99Ms": percentile(work, 0.99), "maxMs": work.max() ?? 0, "frameBudget": frameBudget(work),
        "intervalP95Ms": percentile(ticks, 0.95), "lateIntervals": late, "missedTicks": missed,
        "counters": counters, "pass": passed]
    }
  }

  static func operationAudit(_ doc: Document, _ arguments: [String]) -> [String: Any] {
    let host = makeTaskHost(doc)
    defer { host.window.orderOut(nil) }
    let view = host.view, clip = host.scroll.contentView
    let storage = view.textStorage!
    let end = NSRange(location: NSNotFound, length: 0)
    var samples = [String: [Double]](), failures = [String]()
    var diagnosticAtFirstFailure: String?
    var preparationEvents = [String: [String]]()
    var movements = [[String: Any]]()
    var maxInnerOffset: CGFloat = 0
    func select(_ i: Int, _ n: Int = 0) { view.setSelectedRange(NSRange(location: i, length: n)) }
    func type(_ text: String) { view.insertText(text, replacementRange: end) }
    func caret() -> CGFloat {
      let offset = abs(view.enclosingScrollView?.contentView.bounds.minY ?? 0)
      if offset > 1 && maxInnerOffset <= 1 { failures.append("nestedScroll") }
      maxInnerOffset = max(maxInnerOffset, offset)
      guard let rect = view.caretSelectionRect(for: view.selectedRange()) else {
        failures.append("missing caret")
        return 0
      }
      return view.convert(rect, to: host.scroll.documentView).midY - clip.documentVisibleRect.minY
    }
    func center(_ fraction: CGFloat = 0.30) {
      view.scrollRangeToVisible(view.selectedRange())
      pump(0.15)
      // A cold long-distance seek refines estimated fragment positions.
      // Settle only the setup seek. Never recenter inside a measured edit.
      for _ in 0..<8 {
        var bounds = clip.bounds
        let delta = caret() - bounds.height * fraction
        if abs(delta) < 2 { break }
        bounds.origin.y += delta
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        host.scroll.reflectScrolledClipView(clip)
        pump(0.1)
      }
      let y = caret()
      if !(0...clip.bounds.height).contains(y) { failures.append("offscreen setup caret: \(y)") }
    }
    func measure(_ name: String, track: Bool = false, wait: Double = 0.03, _ action: () -> Void) {
      let y = clip.bounds.minY, before = track ? caret() : 0
      let start = nowNanos()
      action()
      host.window.displayIfNeeded()
      samples[name, default: []].append(ms(nowNanos() - start))
      pump(wait)
      guard track else { return }
      let after = caret(), dy = clip.bounds.minY - y
      if abs(dy) > 0.5 || abs(after - before) > 1 {
        movements.append(["action": name, "before": before, "after": after, "scroll": dy,
          "inner": view.enclosingScrollView?.contentView.bounds.minY ?? 0])
      }
      if before > 50 && before < clip.bounds.height - 90 && (abs(dy) > 1 || abs(after - before) > 55) {
        failures.append("jump." + name)
      }
    }
    let text = storage.mutableString
    let middle = NSRange(location: storage.length * 2 / 3, length: 0)
    select(NSMaxRange(text.paragraphRange(for: middle)))
    center()
    type("\n\n\n")
    let anchor = view.selectedRange().location - 2
    select(anchor + 1)
    center()
    let media = mediaFixtures(arguments)
    for (name, bytes) in media {
      let n = view.currentEmbeds().count
      var ready: Double?
      var loadEvents = [String]()
      let start = nowNanos()
      MediaLoadProbe.prepared = { title in
        if title == name && ready == nil { ready = ms(nowNanos() - start) }
      }
      MediaLoadProbe.event = { title, event in
        loadEvents.append("\(title):\(event)")
      }
      measure("attach." + name, wait: 0.01) { view.attach?(bytes, name) }
      let timeout = Date().addingTimeInterval(3)
      while ready == nil && Date() < timeout { pump(0.01) }
      MediaLoadProbe.prepared = nil
      MediaLoadProbe.event = nil
      if let ready { samples["prepare." + name] = [ready] }
      else {
        failures.append("prepare." + name)
        preparationEvents[name] = loadEvents
        if diagnosticAtFirstFailure == nil { diagnosticAtFirstFailure = host.diagnostics?() }
      }
      if view.currentEmbeds().count != n + 1 {
        failures.append(name)
        if diagnosticAtFirstFailure == nil { diagnosticAtFirstFailure = host.diagnostics?() }
      }
      if name == "test.mp4" {
        let attachment = HaruEmbedAttachment(embedID: UUID().uuidString, title: name, kindRaw: "video")
        var reads = 0
        attachment.loadData = { reads += 1; return bytes }
        let session = InlineVideoSession(key: .init(scope: "audit", assetKey: attachment.mediaKey, pixelSize: 0))
        let first = UUID(), second = UUID()
        session.attach(first, to: attachment)
        for _ in 0..<20 {
          session.detach(first)
          session.attach(first, to: attachment)
        }
        let deadline = Date().addingTimeInterval(3)
        while session.player == nil && !session.unavailable && Date() < deadline { pump(0.01) }
        let original = session.player
        original?.isMuted = true
        original?.play()
        for _ in 0..<100 {
          session.attach(second, to: attachment)
          session.detach(first)
          session.detach(second)
          session.attach(first, to: attachment)
        }
        pump(0.05)
        if original == nil || original !== session.player || reads != 1 || original?.rate == 0 {
          failures.append("videoRemount")
        }
        session.detach(first)
        pump(0.1)
        if let original, original.rate != 0 { failures.append("videoOffscreenPause") }
      }
    }
    select(anchor)
    center()
    let repetitions = arguments.contains("--quick") ? 1 : 3
    let lines = ["dfsdfsdfsdfsdfsdfsdfsdfsdfsdfsdfsdfsdfsdfsdfsdf", "sfsdf", "sdfsdfs", "df", "sdf",
      "sdfsdf", "sdfsdfsdfsd", "fsdfs", "dfsdfsdf", "sdf", "s", "dfsdfsdfsdfsdfsdfsdfsdfsdfsdf"]
    for cycle in 0..<repetitions {
      center()
      for line in lines {
        for char in line {
          measure("typeAboveImage", track: true, wait: 0.008) { type(String(char)) }
        }
        measure("returnAboveImage", track: true) { view.insertNewline(nil) }
      }
      center([0.30, 0.75, 0.50][cycle])
      measure("slash.open", track: true) { type("/") }
      for char in "call" { measure("slash.filter", track: true) { type(String(char)) } }
      measure("slash.dismiss", track: true) {
        if view.suggestionKey?(.cancel) != true { failures.append("dismiss") }
      }
      guard view.selectedRange().location >= 5 else {
        failures.append("slash selection")
        break
      }
      select(view.selectedRange().location - 5, 5)
      type("")
    }
    let expected = String(repeating: lines.joined(separator: "\n") + "\n", count: repetitions)
    if text.range(of: expected).location != anchor || view.selectedRange().location != anchor + expected.utf16.count
      || !view.currentEmbeds().contains(where: { $0.0 == anchor + expected.utf16.count + 1 }) {
      failures.append("text or image position")
    }
    for char in "/call" { measure("slash.query", track: true) { type(String(char)) } }
    var slashEvents = [[String: Any]]()
    let trigger = view.selectedRange()
    view.caretJumpObserver = { event in
      slashEvents.append(["kind": event.kind.rawValue, "phase": event.phase,
        "before": event.beforeSelection.location, "after": event.afterSelection.location,
        "fromY": event.beforeCaretRect.minY, "toY": event.afterCaretRect.minY])
    }
    measure("slash.accept", track: true) { view.insertTab(nil) }
    view.caretJumpObserver = nil
    let completionCaret = view.selectedRange()
    if view.selectedRange().location < anchor || view.selectedRange().location > storage.length ||
      text.substring(with: NSRange(location: anchor, length: view.selectedRange().location - anchor)).contains("/call") {
      failures.append("completion")
    }
    for _ in 0..<repetitions {
      for action in WritingAction.all + [.callout] + WritingAction.blocks where action.command != "link" {
        host.window.makeFirstResponder(view)
        select(storage.length)
        type("\n\nsample\n\n")
        select(storage.length - 8, 6)
        view.scrollRangeToVisible(view.selectedRange())
        pump(0.04)
        if action.title == "Body" { view.applyStyle(WritingAction.headings[0]) }
        let revision = view.documentRevision
        measure("format." + action.title) { view.applyStyle(action) }
        if revision == view.documentRevision { failures.append("format." + action.title) }
      }
      for command in ["collapse", "formula", "footnote"] {
        host.window.makeFirstResponder(view)
        select(storage.length)
        type("\n\n")
        let length = HaruBlockSentinel.logicalLength(of: storage)
        measure("insert." + command) { view.executeSlashCommand(command, replacing: view.selectedRange()) }
        if HaruBlockSentinel.logicalLength(of: storage) <= length { failures.append(command) }
      }
      for (name, markdown) in [("wiki", "[[Example]]"), ("link", "[link](https://example.org)"), ("mermaid", "```mermaid\ngraph TD\nA --> B\n```"),
        ("latex", "$$\nx^2\n$$"), ("table", "| A | B |\n| --- | --- |\n| 1 | 2 |"), ("code", "```swift\nlet x = 1\n```")] {
        select(storage.length)
        let length = storage.length
        measure("paste." + name) { view.pasteText("\n\n" + markdown + "\n\n", from: NSPasteboardItem()) }
        if storage.length <= length { failures.append("paste." + name) }
      }
    }
    pump(0.5)
    if host.verifySaved?() != true { failures.append("reopen") }
    var results = [String: Any]()
    for (key, times) in samples {
      results[key] = ["samples": times.count, "p50Ms": percentile(times, 0.5),
        "p95Ms": percentile(times, 0.95), "p99Ms": percentile(times, 0.99), "maxMs": times.max() ?? 0] as [String: Any]
    }
    return ["operations": results, "maxInnerOffset": maxInnerOffset, "movements": movements,
      "preparationEvents": preparationEvents, "slashEvents": slashEvents,
      "slashBefore": trigger.location, "slashAfter": completionCaret.location,
      "failures": failures, "diagnostic": diagnosticAtFirstFailure ?? host.diagnostics?() ?? "unavailable",
      "pass": failures.isEmpty]
  }

  // Inspect both sides of the run-loop boundary. A delayed caret reveal
  // can pass every settled-position check yet flash a blank line every key.
  static func returnAudit(_ doc: Document) -> [String: Any] {
    let host = makeTaskHost(doc)
    defer { host.window.orderOut(nil) }
    let view = host.view, clip = host.scroll.contentView
    let storage = view.textStorage!
    let marker = "How your 18 points should integrate into this structure."
    let line = NSMaxRange(storage.mutableString.paragraphRange(for: NSRange(location: storage.length / 3, length: 0)))
    view.setSelectedRange(NSRange(location: line, length: 0))
    view.insertText(String(repeating: "\n", count: 40) + marker + "\n\n",
      replacementRange: NSRange(location: NSNotFound, length: 0))
    let start = line + 40
    view.setSelectedRange(NSRange(location: start, length: 0))
    view.scrollRangeToVisible(view.selectedRange())
    pump(0.35)
    func bottomGap() -> CGFloat {
      guard let rect = view.caretSelectionRect(for: view.selectedRange()) else { return -1000 }
      return clip.documentVisibleRect.maxY - view.convert(rect, to: host.scroll.documentView).maxY
    }
    var target = clip.bounds
    target.origin.y += 12 - bottomGap()
    clip.scroll(to: clip.constrainBoundsRect(target).origin)
    host.scroll.reflectScrolledClipView(clip)
    pump(0.2)
    var immediate = [CGFloat](), settled = [CGFloat]()
    let count = CommandLine.arguments.contains("--quick") ? 12 : 60
    for i in 0..<count {
      let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.window.windowNumber,
        context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: i > 0, keyCode: 36)!
      view.keyDown(with: event)
      host.window.displayIfNeeded()
      immediate.append(bottomGap())
      pump(0.032)
      settled.append(bottomGap())
    }
    let expected = start + count
    let preserved = view.selectedRange() == NSRange(location: expected, length: 0)
      && storage.mutableString.substring(from: start).hasPrefix(String(repeating: "\n", count: count) + marker)
    let late = zip(immediate, settled).filter { abs($0 - $1) > 1 }.count
    let clipped = (immediate + settled).filter { $0 < -1 }.count
    return ["keys": count, "lateReveals": late, "clippedSamples": clipped, "immediateGap": immediate,
      "settledGap": settled, "preserved": preserved, "pass": preserved && late == 0 && clipped == 0]
  }

  // Exercise the live TextKit provider, including the interval between
  // synchronous layout and the following run-loop turn.
  static func videoAudit(_ doc: Document) -> [String: Any] {
    let host = makeTaskHost(doc)
    defer { host.window.orderOut(nil) }
    let view = host.view
    func fail(_ reason: String) -> [String: Any] { ["pass": false, "failures": [reason]] }
    guard let storage = view.textStorage,
      let position = view.currentEmbeds().first(where: {
        (storage.attribute(.attachment, at: $0.0, effectiveRange: nil) as? HaruEmbedAttachment)?.kindRaw == "video"
      })?.0 else { return fail("Missing synthetic video") }
    let end = NSRange(location: NSNotFound, length: 0)
    view.setSelectedRange(NSRange(location: position, length: 0))
    view.insertText("\n\n", replacementRange: end)
    view.setSelectedRange(NSRange(location: position + 1, length: 0))
    view.scrollRangeToVisible(view.selectedRange())
    pump(0.25)
    func findPlayer(_ root: NSView) -> AVPlayerView? {
      if let player = root as? AVPlayerView { return player }
      for child in root.subviews {
        if let player = findPlayer(child) { return player }
      }
      return nil
    }
    guard let caret = view.caretSelectionRect(for: view.selectedRange()) else { return fail("Missing caret") }
    let clip = host.scroll.contentView
    var target = clip.bounds
    target.origin.y = view.convert(caret, to: host.scroll.documentView).minY - 64
    clip.scroll(to: clip.constrainBoundsRect(target).origin)
    host.scroll.reflectScrolledClipView(clip)
    let deadline = Date().addingTimeInterval(4)
    while findPlayer(view)?.isReadyForDisplay != true && Date() < deadline { pump(0.01) }
    guard let original = findPlayer(view), original.isReadyForDisplay, let player = original.player else {
      return fail("Video never became ready")
    }
    player.isMuted = true
    player.play()
    defer { player.pause() }
    let startDeadline = Date().addingTimeInterval(2)
    while player.currentTime().seconds < 0.05 && Date() < startDeadline { pump(0.01) }
    let start = player.currentTime().seconds
    guard start >= 0.05 else { return fail("Video never started before editing") }
    var samples = 0, hidden = 0, replaced = 0, unready = 0, paused = 0
    func sample() {
      samples += 1
      guard let current = findPlayer(view), current.window === host.window,
        !current.isHiddenOrHasHiddenAncestor, !current.visibleRect.isEmpty else { hidden += 1; return }
      if current !== original || current.player !== player { replaced += 1 }
      if player.rate == 0 { paused += 1 }
      if !current.isReadyForDisplay || current.videoBounds.isEmpty { unready += 1 }
    }
    for step in 0..<48 {
      if step % 12 == 11 { view.deleteBackward(nil) }
      else if step % 12 == 10 { view.insertNewline(nil) }
      else { view.insertText("ㅎ", replacementRange: end) }
      host.window.displayIfNeeded()
      sample()
      pump(0.018)
      sample()
    }
    let elapsed = player.currentTime().seconds - start
    return ["samples": samples, "hidden": hidden, "replaced": replaced, "unready": unready,
      "paused": paused, "playbackSeconds": elapsed.isFinite ? elapsed : 0,
      "pass": hidden + replaced + unready + paused == 0 && elapsed > 0.25]
  }

  static func scrollAudit(_ arguments: [String]) -> Bool {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("haru-scroll-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    setenv("HARU_TEST_DIR", root.path, 1)
    UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain)
    UserDefaults.standard.setVolatileDomain(["TaskRightSidebarVisible": true, "TaskSidebarVisible": true, "TaskSidebarWidth": 210,
      "TaskSplit.v2": Data()], forName: UserDefaults.argumentDomain)
    var doc: Document
    if let i = arguments.firstIndex(of: "--stress-markdown") {
      guard i + 1 < arguments.count, let text = try? String(contentsOfFile: arguments[i + 1], encoding: .utf8),
        !text.isEmpty else { exit(2) }
      doc = Document(name: "external", body: text, runs: nil, embeds: [])
    } else {
      doc = arguments.contains("--rich-blocks")
        ? Document(name: "mixed-markdown", body: mixedMarkdown(bytes: 100 * 1024), runs: nil, embeds: [])
        : mixedDocument(bytes: 100 * 1024)
    }
    if arguments.contains("--rich-blocks") {
      let rich = RichDocument.pasted(String(repeating: richFixture + "\n", count: 32) + doc.body)
      if doc.name != "external" { checkMixedMarkdown(rich) }
      doc = Document(name: doc.name + "-rich", body: rich.body, runs: rich.runs, embeds: rich.embeds)
    }
    NSApp.setActivationPolicy(.regular)
    NSApp.finishLaunching()
    NSApp.activate(ignoringOtherApps: true)
    if arguments.contains("--video-audit") && !["--task-window", "--rich-blocks", "--media-dir"].allSatisfy(arguments.contains) {
      print("Video audit requires --task-window --rich-blocks --media-dir <directory>")
      exit(2)
    }
    let editing = arguments.contains("--edit-audit") || arguments.contains("--middle-audit")
    if (editing || arguments.contains("--operation-audit")) && !arguments.contains("--task-window") {
      print("Editing and operation audits require --task-window")
      exit(2)
    }
    var rows = [[String: Any]]()
    if arguments.contains("--video-audit") {
      rows.append(videoAudit(doc))
    } else if arguments.contains("--return-audit") {
      rows.append(returnAudit(doc))
    } else if arguments.contains("--operation-audit") {
      rows.append(operationAudit(doc, arguments))
    } else {
      for hz in [60, 120] {
        for speed: CGFloat in [2400, 36000] {
          rows.append(autoreleasepool {
            ScrollProbe(doc: doc, hz: hz, speed: speed,
              seconds: arguments.contains("--quick") ? 2 : (editing ? 16 : 8)).run()
          })
        }
      }
    }
    let report: [String: Any] = ["bytes": doc.body.utf8.count, "document": doc.name, "scroll": rows,
      "backgroundTasks": arguments.contains("--large-library") ? 1500 : 0,
      "taskWindow": arguments.contains("--task-window")]
    let data = try! JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    if let i = arguments.firstIndex(of: "--output"), i + 1 < arguments.count {
      do { try data.write(to: URL(fileURLWithPath: arguments[i + 1]), options: .atomic) }
      catch { print(error); exit(2) }
    }
    print(String(decoding: data, as: UTF8.self))
    return !arguments.contains("--strict") || rows.allSatisfy { $0["pass"] as? Bool == true }
  }

  @MainActor static func main() async {
    _ = NSApplication.shared
    let arguments = CommandLine.arguments
    if arguments.contains("--video-audit") || arguments.contains("--return-audit") || arguments.contains("--middle-audit") || arguments.contains("--operation-audit") || arguments.contains("--scroll-audit") || arguments.contains("--edit-audit") { exit(scrollAudit(arguments) ? 0 : 1) }
    if arguments.contains("--display-audit") {
      NSApp.setActivationPolicy(.regular)
      NSApp.finishLaunching()
      ResizeProbe().run()
      return
    }
    if arguments.contains("--window-audit") || arguments.contains("--bookmark-audit") || arguments.contains("--embed-audit") {
      NSApp.setActivationPolicy(.regular)
      NSApp.finishLaunching()
      var checks: [[String: Any]] = []
      runProductionAcceptance(assertions: &checks)
      print(checks)
      if checks.contains(where: { $0["pass"] as? Bool == false }) { exit(1) }
      return
    }
    let quick = arguments.contains("--quick")
    let strict = arguments.contains("--strict")
    let jsonOnly = arguments.contains("--json")
    if arguments.contains("--stress") {
      let corpusIndex = arguments.firstIndex(of: "--stress-markdown")
      let corpus = corpusIndex.flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
      runStressWorkload(markdownPath: corpus, quick: quick)
      return
    }
    let acceptanceOnly = arguments.contains("--acceptance-only")
    var outputPath: String?
    if let index = arguments.firstIndex(of: "--output"), index + 1 < arguments.count {
      outputPath = arguments[index + 1]
    }
    var assertions: [[String: Any]] = []
    runSemanticBlocks(assertions: &assertions)
    runTransactions(assertions: &assertions)
    runHistoryAcceptance(assertions: &assertions)
    runEditingFrames(quick: quick, assertions: &assertions)
    if arguments.contains("--transactions-only") {
      for check in assertions { print(check) }
      print(results["editingFrames"] ?? [:])
      exit(assertions.allSatisfy { $0["pass"] as? Bool == true } ? 0 : 1)
    }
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
    runOpeningHeight(assertions: &assertions)
    checkPublicationBody(assertions: &assertions)
    checkEmptyBlockHints(assertions: &assertions)
    checkWrappedCodeDrawing(assertions: &assertions)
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
