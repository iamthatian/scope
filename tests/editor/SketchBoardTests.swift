// swiftc -D TASKS apple/Packages/HaruEditor/PencilSheet.swift tests/editor/SketchBoardTests.swift -o /tmp/SketchBoardTests
import AppKit

@main struct SketchBoardTests {
  @MainActor static func main() {
    _ = NSApplication.shared
    let box = SketchBoard.Mark(tool: .box, points: [.zero, CGPoint(x: 200, y: 100)], width: 3, color: 0)
    precondition(!box.hit(CGPoint(x: 100, y: 50), tolerance: 7))
    precondition(box.hit(CGPoint(x: 100, y: 2), tolerance: 7))
    let text = SketchBoard.Mark(tool: .text, points: [CGPoint(x: 10, y: 20)], width: 1,
      color: 1, text: "한글 👋🏽")
    for board in [SketchBoard(), SketchBoard(marks: [box, text])] {
      guard let bytes = board.png(), let reopened = SketchBoard.read(bytes) else {
        fatalError("Missing editable source")
      }
      precondition(reopened == board)
      let bitmap = NSBitmapImageRep(data: bytes)
      precondition(bitmap?.pixelsWide == 1280 && bitmap?.pixelsHigh == 720)
    }
    precondition(SketchBoard.read(Data()) == nil)
    print("Board previews, editable source, Unicode and stroke hit testing passed")
  }
}
