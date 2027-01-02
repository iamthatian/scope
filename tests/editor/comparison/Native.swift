import AppKit

// Built only by check-editor-surfaces.zsh with the private benchmark pasteboard.
@main struct NativeComparison {
  @MainActor static func main() {
    _ = NSApplication.shared
    final class FixtureWindow: NSWindow {
      override var isKeyWindow: Bool { true }
    }
    let window = FixtureWindow(contentRect: NSRect(x: -3000, y: 100, width: 520, height: 300),
      styleMask: .borderless, backing: .buffered, defer: false)

    func run(_ id: String?, _ body: String, _ start: Int, _ length: Int = 0,
      _ kind: String? = nil, _ action: (ListTextView) -> Void) {
      let view = ListTextView(usingTextLayoutManager: true)
      view.frame = window.contentView!.bounds
      view.isRichText = true
      view.allowsUndo = true
      view.baseFont = .systemFont(ofSize: 15)
      view.textContainer?.size = CGSize(width: 520, height: CGFloat.greatestFiniteMagnitude)
      window.contentView!.addSubview(view)
      precondition(window.makeFirstResponder(view))
      defer {
        view.editorBoard.releaseGlobally()
        view.removeFromSuperview()
      }
      let runs = kind.map { [RichRun(kind: $0, start: 0, length: body.utf16.count,
        value: $0 == "fence" ? "swift" : "1")] } ?? []
      view.loadRich(body, runs: runs, embeds: [])
      view.setSelectedRange(NSRange(location: start, length: length))
      action(view)
      guard let id else { return }
      let snapshot = view.projection.publication(in: view.textStorage!)
      let result: [String: Any] = [
        "id": id, "text": snapshot.body, "caret": view.selectedRange().location,
        "length": view.selectedRange().length,
        "marks": snapshot.runs.map { "\($0.kind):\($0.start)+\($0.length)" }.sorted()
      ]
      let data = try! JSONSerialization.data(withJSONObject: result, options: .sortedKeys)
      print(String(decoding: data, as: UTF8.self))
    }
    func enter(_ v: ListTextView) { v.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
    func back(_ v: ListTextView) { v.doCommand(by: #selector(NSResponder.deleteBackward(_:))) }
    func paste(_ v: ListTextView, _ text: String, plain: Bool = false) {
      v.editorBoard.clearContents()
      precondition(v.editorBoard.setString(text, forType: .string))
      if plain { v.pasteAsPlainText(nil) } else { v.paste(nil) }
    }
    run("L01", "1. Alpha\n2. Beta\n3. Gamma", 5, 0, nil, enter)
    run("L02", "• Alpha\n• Beta", 10, 0, nil, back)
    run("L03", "• Alpha\n  • \n• Beta", 12, 0, nil, enter)
    run("L04", "• Alpha\n  • Beta", 12, 0, nil, back)
    run("L05", "• Alpha\n• Beta", 3, 2, nil, enter)
    run("L07", "• Alpha\n• Beta", 7) { $0.deleteForward(nil) }
    run("L09", "1. Alpha\n2. Beta", 5) { enter($0); $0.undo(nil) }
    run("H06", "abcdef", 3, 0, "heading") { $0.doCommand(by: #selector(NSResponder.insertLineBreak(_:))) }
    run("H07", "abcdef", 3, 0, "heading", enter)
    run("P01", "abcdef", 3, 0, "fence") { paste($0, "xx", plain: true) }
    run("P02", "abcdef", 3, 0, "fence") { paste($0, "xx") }
    run("P03", "abcdef", 3, 0, "bold") { paste($0, "xx") }
    run("P04", "abcdef", 3, 0, "heading") { paste($0, "xx") }
    let destination = "https://example.org"
    func checkLink(_ id: String?, _ body: String, _ start: Int, _ length: Int,
      _ kind: String? = nil, ranges: [NSRange]? = nil) {
      run(id, body, start, length, kind) { view in
        let storage = view.textStorage!
        let before = view.projection.publication(in: storage)
        let links = (ranges ?? [NSRange(location: start, length: length)]).map {
          RichRun(kind: "url", start: $0.location, length: $0.length, value: destination)
        }
        @MainActor func verify(_ expected: [RichRun]) {
          let snapshot = view.projection.publication(in: storage)
          precondition(snapshot.body.utf16.elementsEqual(body.utf16))
          precondition(snapshot.runs.count == expected.count && Set(snapshot.runs) == Set(expected),
            "Unexpected URL paste runs for \(body): \(snapshot.runs)")
        }
        paste(view, destination)
        verify(before.runs + links)
        precondition(view.selectedRange() == NSRange(location: start + length, length: 0))
        view.undo(nil)
        verify(before.runs)
        precondition(view.selectedRange() == NSRange(location: start, length: length))
        view.redo(nil)
        verify(before.runs + links)
      }
    }
    checkLink("A25", "a*hi*b", 0, 6)
    checkLink(nil, "abcdef", 1, 3)
    for kind in ["bold", "italic", "heading", "quote"] {
      checkLink(nil, "abcdef", 1, 3, kind)
    }
    checkLink(nil, "  a[1]😀  ", 0, 10)
    checkLink(nil, "one\ntwo", 0, 7, ranges: [NSRange(location: 0, length: 3), NSRange(location: 4, length: 3)])
    precondition(HaruClipboardPlanner.safePasteURL("javascript:alert(1)") == nil)
    run("A26", "Prior\n", 6) { view in
      for char in "**hey**" { view.insertText(String(char), replacementRange: view.selectedRange()) }
      back(view)
    }
    run("A27", "abcdef", 0, 0, "heading", back)
    run("code2", "foo", 3, 0, "fence") { enter($0); enter($0) }
    run("code3", "foo", 3, 0, "fence") { enter($0); enter($0); enter($0) }
  }
}
