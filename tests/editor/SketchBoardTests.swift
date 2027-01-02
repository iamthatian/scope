// Run scripts/check-canvas.sh
import ImageIO
import AppKit

@main struct SketchBoardTests {
  @MainActor static func main() {
    _ = NSApplication.shared
    try! checkMigration()
    checkPencilSheet()
    let box = SketchBoard.Mark(tool: .box, points: [.zero, CGPoint(x: 200, y: 100)], width: 3, color: 0)
    precondition(!box.hit(CGPoint(x: 100, y: 50), tolerance: 7))
    precondition(box.hit(CGPoint(x: 100, y: 2), tolerance: 7))
    var moved = box
    moved.translation = CGPoint(x: 150, y: 80)
    precondition(moved.points == box.points && moved.bounds.minX == 150)
    precondition(moved.hit(CGPoint(x: 250, y: 82), tolerance: 7))
    precondition(!moved.hit(CGPoint(x: 100, y: 2), tolerance: 7))
    precondition(SketchBoard.read(SketchBoard(marks: [moved]).png()!)?.marks == [moved])
    var transformed = box
    transformed.groupID = "pair"
    let pivot = CGPoint(x: 100, y: 50)
    transformed.apply(CanvasDelta(pivot: pivot, factor: 2, angle: .pi/2))
    precondition(abs(transformed.bounds.width - 200) < 0.001)
    precondition(abs(transformed.bounds.height - 400) < 0.001)
    precondition(transformed.hit(CGPoint(x: 0, y: 50), tolerance: 1))
    precondition(!transformed.hit(CGPoint(x: 100, y: 50), tolerance: 1))
    precondition(transformed.points == box.points)
    moved.groupID = "pair"
    moved.id = "second"
    moved.apply(CanvasDelta(pivot: pivot, factor: 2, angle: .pi/2))
    let pair = SketchBoard(marks: [transformed, moved])
    precondition(SketchBoard.read(pair.png()!) == pair)
    let text = SketchBoard.Mark(tool: .text, points: [CGPoint(x: 10, y: 20)], width: 1,
      color: 1, text: "한글 👋🏽")
    for board in [SketchBoard(), SketchBoard(marks: [box, text])] {
      guard let bytes = board.png(), let reopened = SketchBoard.read(bytes) else {
        fatalError("Missing editable source")
      }
      precondition(reopened == board)
      let bitmap = NSBitmapImageRep(data: bytes)
      precondition(bitmap?.pixelsWide == 1280 && bitmap?.pixelsHigh == 720)
      if !board.marks.isEmpty, let bitmap {
        // The red text must be visible in the upper half of the preview,
        // independently of the editable metadata.
        var colored = 0
        for y in stride(from: 260, to: 355, by: 2) {
          for x in stride(from: 440, to: 840, by: 2) {
            if let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
              pixel.redComponent - pixel.greenComponent > 0.25 { colored += 1 }
          }
        }
        precondition(colored > 10)
      }
    }
    precondition(SketchBoard.read(Data()) == nil)
    print("Board previews, editable source, Unicode and stroke hit testing passed")
  }
}

@MainActor private func checkMigration() throws {
  let key = "u1-" + String(repeating: "0", count: 64)
  let cards: [String: BoardCard] = [
    "a": .init(text: "Card", x: 0, y: 3, target: "c", groupID: "pair", scale: 1.2, rotation: .pi/7),
    "b": .init(text: "Pin", x: 30, y: 44, note: "pinned"),
    "c": .init(text: "Ink", x: 40, y: 4, image: key, drawing: key),
    "d": .init(text: "", x: 1, y: 2, ink: [[1,3],[2,7]], weight: 4, pigment: "blue", pressure: [0.2,1]),
  ]
  let doc = CanvasDocument.whiteboard(id: UUID(), cards: cards)
  precondition(doc.elements.map(\.id) == ["link:a", "a", "b", "c", "d"])
  var shuffled = doc
  shuffled.elements.reverse()
  let checked = try CanvasDocument.read(JSONEncoder().encode(shuffled))
  precondition(checked == doc)
  var future = doc
  future.version = 2
  precondition((try? CanvasDocument.read(JSONEncoder().encode(future))) == nil)
  var duplicate = doc
  duplicate.elements.append(doc.elements[0])
  precondition((try? CanvasDocument.read(JSONEncoder().encode(duplicate))) == nil)

  // A pre-migration editable PNG has neither document nor mark identities.
  let legacy = #"{"marks":[{"tool":"pencil.tip","points":[[-2.1,0.3],[0.12345678912345678,44.5]],"width":3,"color":2,"text":""},{"tool":"textformat","points":[[2,3]],"width":1,"color":4,"text":"한글"}]}"#
  let image = NSBitmapImageRep(data: SketchBoard().png()!)!.cgImage!
  func png(_ source: String) -> Data {
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, [kCGImagePropertyPNGDictionary: [
      kCGImagePropertyPNGDescription: source]] as CFDictionary)
    precondition(CGImageDestinationFinalize(dest))
    return data as Data
  }
  let old = png("haru-board-v1:" + Data(legacy.utf8).base64EncodedString())
  var migrated = SketchBoard.read(old)!
  precondition(migrated == SketchBoard.read(old))
  precondition(migrated.marks.map(\.id) == ["mark-0", "mark-1"])
  migrated.marks.reverse()
  guard let saved = migrated.png(), let reopened = SketchBoard.read(saved) else {
    fatalError("Could not round-trip a migrated sketch")
  }
  precondition(reopened == migrated)
  let samples = (0..<256).map { index in
    CGPoint(x: Double(index) / 3.0, y: sin(Double(index)) * 120.0)
  }
  let tools: [SketchBoard.Tool] = [.pen, .marker, .box, .oval, .line, .arrow, .text]
  let all = SketchBoard(marks: tools.enumerated().map { index, tool in
    SketchBoard.Mark(tool: tool, points: tool == .pen ? samples : [samples[4], samples[19]],
                     width: 2.5, color: index % 6, text: "✓")
  })
  guard let data = all.png() else { fatalError("Fractional samples changed") }
  precondition(SketchBoard.read(data) == all)
  precondition(SketchBoard.read(png("ordinary image")) == nil)
  precondition(SketchBoard.read(png("haru-canvas-v1:" + (try! JSONEncoder().encode(future)).base64EncodedString())) == nil)
  print("PASS shared document, stable legacy IDs, order, assets, pressure and unsupported versions")
}

@MainActor private func checkPencilSheet() {
  let original = SketchBoard()
  var saved: SketchBoard?
  var cancelled = false
  let editor = PencilSheet(board: original, save: { saved = SketchBoard.read($0) }, cancel: { cancelled = true })
  let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: .borderless,
                        backing: .buffered, defer: false)
  window.contentView = editor
  editor.layoutSubtreeIfNeeded()
  let controls = editor.subviews.compactMap { $0 as? NSStackView }.flatMap(\.arrangedSubviews)
  let buttons = controls.compactMap { $0 as? NSButton }
  func press(_ name: String) {
    guard let button = buttons.first(where: { $0.title == name || $0.toolTip == name }), button.isEnabled else {
      fatalError("Missing enabled control \(name)")
    }
    button.performClick(nil)
  }
  func event(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: editor.convert(CGPoint(x: x, y: y), to: nil),
      modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
  }
  editor.mouseDown(with: event(.leftMouseDown, x: 450, y: 300))
  editor.mouseDragged(with: event(.leftMouseDragged, x: 520, y: 320))
  editor.mouseUp(with: event(.leftMouseUp, x: 520, y: 320))
  press(String(localized: "Save"))
  guard let drawn = saved, drawn.marks.count == 1, let mark = drawn.marks.first else {
    fatalError("Stroke was not saved")
  }
  precondition(mark.tool == .pen && mark.points.count == 2)
  precondition(mark.points[0] == CGPoint(x: 640, y: 360))
  precondition(mark.points[1].x > mark.points[0].x && mark.points[1].y > mark.points[0].y)
  press(String(localized: "Undo"))
  press(String(localized: "Save"))
  precondition(saved == original)
  press(String(localized: "Redo"))
  press(String(localized: "Save"))
  precondition(saved == drawn)
  press(String(localized: "Cancel"))
  precondition(cancelled)
  print("PASS native whiteboard input, camera, undo, redo, save and cancel")
}
