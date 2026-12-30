// Standalone AppKit control. Run from the repository root with
// swift -swift-version 6 -module-cache-path build/modules tests/editor/NativeCaret.swift
import AppKit

@MainActor
func fixture() -> NSAttributedString {
  let result = NSMutableAttributedString(string: "Heading\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 24)])
  result.append(NSAttributedString(string: "\nlet x = 1\n", attributes: [
    .font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
  ]))
  let image = NSImage(size: NSSize(width: 120, height: 72), flipped: false) { rect in
    NSColor.systemBlue.setFill()
    rect.fill()
    return true
  }
  let attachment = NSTextAttachment()
  attachment.attachmentCell = NSTextAttachmentCell(imageCell: image)
  result.append(NSAttributedString(attachment: attachment))
  result.append(NSAttributedString(string: "\nBody", attributes: [.font: NSFont.systemFont(ofSize: 16)]))
  return result
}

@MainActor
func indicator(in view: NSView) -> NSTextInsertionIndicator? {
  if let caret = view as? NSTextInsertionIndicator, !caret.isHiddenOrHasHiddenAncestor,
    caret.displayMode != .hidden, caret.alphaValue > 0, !caret.visibleRect.isEmpty
  { return caret }
  for child in view.subviews {
    if let caret = indicator(in: child) { return caret }
  }
  return nil
}

@MainActor
func run(modern: Bool) -> Bool {
  let frame = NSRect(x: 0, y: 0, width: 420, height: 158)
  let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
  window.title = modern ? "TextKit 2" : "TextKit 1"
  window.center()
  let scroll = NSScrollView(frame: frame)
  window.contentView = scroll
  let view = NSTextView(usingTextLayoutManager: modern)
  view.frame = frame
  view.isRichText = true
  view.allowsUndo = true
  view.isVerticallyResizable = true
  view.maxSize = NSSize(width: frame.width, height: CGFloat.greatestFiniteMagnitude)
  view.textContainer?.widthTracksTextView = true
  view.textContainer?.containerSize = view.maxSize
  scroll.documentView = view
  view.textStorage!.setAttributedString(fixture())
  var expected = view.string
  view.setSelectedRange(NSRange(location: expected.utf16.count, length: 0))
  NSApp.activate(ignoringOtherApps: true)
  window.makeKeyAndOrderFront(nil)
  defer { window.orderOut(nil) }
  window.makeFirstResponder(view)
  var passed = true
  var previous: NSRect?
  func settle() {
    let deadline = Date(timeIntervalSinceNow: 0.06)
    while Date() < deadline, let event = NSApp.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) {
      NSApp.sendEvent(event)
      NSApp.updateWindows()
    }
  }
  func check(_ step: String) {
    settle()
    guard window.isKeyWindow, window.firstResponder === view else {
      print(window.title, step, "INCONCLUSIVE: test window lost focus")
      exit(2)
    }
    let range = view.selectedRange()
    // Observe the native indicator before querying input geometry, which can force layout.
    let caret = indicator(in: view).map { view.convert($0.bounds, from: $0) } ?? .zero
    let screen = view.firstRect(forCharacterRange: range, actualRange: nil)
    let input = view.convert(window.convertFromScreen(screen), from: nil)
    let advances = step == "return" || step == "empty"
    let stableLine = previous.map {
      abs(caret.height - $0.height) <= 1
        && (advances ? caret.minY > $0.minY : abs(caret.minY - $0.minY) <= 1)
    } ?? true
    previous = caret
    let ok = stableLine
      && (view.textLayoutManager != nil) == modern && view.string == expected
      && range == NSRange(location: expected.utf16.count, length: 0)
      && caret.intersects(view.visibleRect) && input.height > 0
      && abs(input.minX - caret.minX) <= 2 && abs(input.midY - caret.midY) <= 2
    print(window.title, step, ok ? "PASS" : "FAIL", range,
      "indicator", NSStringFromRect(caret), "input", NSStringFromRect(input),
      "focus", window.isKeyWindow)
    passed = passed && ok
  }
  func key(_ code: UInt16, _ characters: String, _ insertion: String) {
    expected += insertion
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: code)!)
    }
  }
  let deadline = Date(timeIntervalSinceNow: 2)
  repeat { settle() } while !window.isKeyWindow && Date() < deadline
  view.scrollRangeToVisible(view.selectedRange())
  check("body")
  key(36, "\r", "\n")
  check("return")
  key(36, "\r", "\n")
  check("empty")
  view.breakUndoCoalescing()
  key(0, "a", "a")
  check("typed")
  view.undoManager?.undo()
  expected.removeLast()
  check("undo")
  view.scroll(.zero)
  let scrolled = view.visibleRect.minY
  settle()
  view.scrollRangeToVisible(view.selectedRange())
  check("reveal")
  if view.visibleRect.minY <= scrolled {
    print(window.title, "FAIL: reveal did not scroll")
    passed = false
  }
  return passed
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.finishLaunching()
app.activate(ignoringOtherApps: true)
let legacy = run(modern: false)
let modern = run(modern: true)
exit(legacy && modern ? 0 : 1)
