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
      let view = NativeTextSystem.makeEditor()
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
    for operation in ["cut", "backspace", "forward"] {
      let body = "1. A\n2. B\n3. C"
      run(nil, body, 5, 5) { view in
        let storage = view.textStorage!
        view.loadRich(body, runs: [RichRun(kind: "bold", start: 8, length: 1, value: "1"),
          RichRun(kind: "italic", start: 13, length: 1, value: "1")], embeds: [])
        view.setSelectedRange(NSRange(location: 5, length: 5))
        let before = view.projection.publication(in: storage)
        let ids = before.nativeBlocks.blocks.map(\.id)
        switch operation {
        case "cut":
          view.cut(nil)
          let data = view.editorBoard.data(forType: NSPasteboard.PasteboardType(HaruClipboardTypes.nativeFragmentID))
          let fragment = HaruRichClipboardFragment.decode(data)
          precondition(fragment?.text == "2. B\n" && fragment?.runs.first?.kind == "bold")
        case "backspace": back(view)
        default: view.doCommand(by: #selector(NSResponder.deleteForward(_:)))
        }
        let after = view.projection.publication(in: storage)
        precondition(after.body == "1. A\n2. C" && view.selectedRange() == NSRange(location: 8, length: 0))
        precondition(after.runs.count == 1 && after.runs.first?.kind == "italic" && after.runs.first?.start == 8)
        precondition(after.nativeBlocks.blocks.map(\.id) == [ids[0], ids[2]])
        precondition(view.performSemanticUndo() && view.selectedRange() == NSRange(location: 5, length: 5))
        precondition(view.projection.publication(in: storage).nativeBlocks == before.nativeBlocks)
        precondition(view.performSemanticRedo() && view.selectedRange() == NSRange(location: 8, length: 0))
        precondition(view.projection.publication(in: storage).nativeBlocks == after.nativeBlocks)
      }
    }
    for (body, removed, result) in [
      ("9. A\n10. B\n11. C\n1. D", "9. A\n", "9. B\n10. C\n1. D"),
      ("1. A\n  4. B\n  5. C\n2. D", "  4. B\n", "1. A\n  4. C\n2. D"),
      ("1. A\n  1. B\n2. C\n3. D\n  1. E", "1. A\n  1. B\n2. C\n", "1. D\n  1. E"),
      ("1. A\n2. B\n3. C", "A\n2. B", "1. \n2. C"),
      ("1. A\n2. B", "2. B", "1. A\n")
    ] {
      let selected = (body as NSString).range(of: removed)
      run(nil, body, selected.location, selected.length) { view in
        view.cut(nil)
        let actual = HaruBlockSentinel.logicalString(of: view.textStorage!)
        precondition(actual == result, "Cut \(removed.debugDescription) from \(body.debugDescription) returned \(actual.debugDescription)")
        precondition(view.performSemanticUndo() && view.string == body && view.selectedRange() == selected)
        precondition(view.performSemanticRedo() && HaruBlockSentinel.logicalString(of: view.textStorage!) == result)
      }
    }
    do {
      let shared = EditorSession.DocumentState()
      let record = UUID()
      autoreleasepool {
        run(nil, "abcdef", 1, 2) { view in
          view.projection.bind(to: shared, record: record)
          view.replaceRich(view.selectedRange(), with: NSAttributedString(string: "Z"))
          precondition(view.string == "aZdef")
          _ = view.projection.publication(in: view.textStorage!)
          window.makeFirstResponder(nil)
          view.removeFromSuperview()
          precondition(view.window == nil)
        }
      }
      run(nil, "aZdef", 0) { view in
        view.projection.bind(to: shared, record: record)
        precondition(view.performSemanticUndo())
        precondition(view.string == "abcdef" && view.selectedRange() == NSRange(location: 1, length: 2))
        precondition(view.performSemanticRedo())
        precondition(view.string == "aZdef" && view.selectedRange() == NSRange(location: 2, length: 0))
      }
    }
    run(nil, "abc", 1, 1) { view in
      let shared = EditorSession.DocumentState()
      let record = UUID()
      view.projection.bind(to: shared, record: record)
      var pending: HaruPasteContext?
      @MainActor func begin() -> HaruPasteContext {
        let target = HaruPasteContext(projection: view.projection, generation: view.documentRevision,
          selection: view.selectedRange())!
        pending = target
        return target
      }
      @MainActor func deliver(_ target: HaruPasteContext) -> Bool {
        target.consume(&pending, projection: view.projection, generation: view.documentRevision,
          selection: view.selectedRange(), editable: view.isEditable)
      }
      let abandoned = begin()
      let accepted = begin()
      precondition(!deliver(abandoned) && deliver(accepted) && !deliver(accepted))
      let moved = begin()
      view.setSelectedRange(NSRange(location: 2, length: 0))
      precondition(!deliver(moved))
      let locked = begin()
      view.isEditable = false
      precondition(!deliver(locked))
      view.isEditable = true
      let rebound = begin()
      view.projection.bind(to: EditorSession.DocumentState(), record: UUID())
      view.projection.bind(to: shared, record: record)
      precondition(!deliver(rebound))
      let changed = begin()
      view.replaceRich(NSRange(location: 0, length: 1), with: NSAttributedString(string: "x"))
      view.setSelectedRange(changed.selection)
      precondition(!deliver(changed))
    }
    run(nil, "abc", 1, 1) { view in
      let attachments = ["file1", "file2"].map { HaruEmbedAttachment(embedID: $0, kindRaw: "file") }
      precondition(view.insertEmbeds(attachments))
      precondition(view.string == "a\n\u{fffc}\n\u{fffc}\nc")
      view.undoManager?.undo()
      precondition(view.string == "abc")
      view.undoManager?.redo()
      precondition(view.string == "a\n\u{fffc}\n\u{fffc}\nc")
    }
    // A peer inserted text inside a single local insertion. Undo must
    // preserve the peer's UTF-16 span, and redo must surround it again.
    for grouped in [false, true] {
      run(nil, "[]", 1) { view in
        if grouped { type("a🌱b", in: view) }
        else { view.insertText("a🌱b", replacementRange: view.selectedRange()) }
        _ = view.projection.publication(in: view.textStorage!)
        precondition(view.editorHistory.undoDepth == 1)
        let mark = RichRun(kind: "bold", start: 2, length: 1, value: "1")
        precondition(view.loadRich("[a한🌱b]", runs: [mark], embeds: []))
        precondition(view.performSemanticUndo() && view.string == "[한]")
        precondition(view.textStorage!.attribute(RichRun.key("bold"), at: 1, effectiveRange: nil) != nil)
        precondition(view.performSemanticRedo() && view.string == "[a한🌱b]")
        precondition(view.textStorage!.attribute(RichRun.key("bold"), at: 2, effectiveRange: nil) != nil)
      }
    }
    run(nil, "abcdef", 5) { view in
      for _ in 0..<4 {
        view.doCommand(by: #selector(NSResponder.moveBackwardAndModifySelection(_:)))
      }
      let original = view.historyBookmark()
      guard case .text(let anchor, let head, _) = original else { preconditionFailure() }
      precondition(anchor.offset == 5 && head.offset == 1)
      view.replaceRich(view.selectedRange(), with: NSAttributedString(string: "Z"))
      precondition(view.performSemanticUndo())
      precondition(view.historyBookmark() == original)
    }
    run(nil, "end", 3) { view in
      view.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      precondition(view.hasMarkedText())
      let generation = view.documentRevision
      view.finishCompositionForHandoff()
      precondition(!view.hasMarkedText() && view.string == "end한" && view.documentRevision == generation + 1)
      view.finishCompositionForHandoff()
      precondition(view.documentRevision == generation + 1)
    }
    run(nil, "abcdef", 1, 2, "bold") { view in
      view.copy(nil)
      precondition(view.editorBoard.data(forType: .init(HaruClipboardTypes.sliceID)) != nil)
      view.setSelectedRange(NSRange(location: 5, length: 0))
      let before = view.projection.session.revision
      view.paste(nil)
      precondition(view.string == "abcdebcf" && view.selectedRange().location == 7)
      precondition(view.projection.session.revision == before + 1)
      view.undoManager?.undo()
      precondition(view.string == "abcdef")
      view.undoManager?.redo()
      precondition(view.string == "abcdebcf")
    }
    run(nil, "One\nTwo", 0, 7) { view in
      @MainActor func ids() -> [String] {
        view.projection.publication(in: view.textStorage!).nativeBlocks.blocks.map(\.id)
      }
      let original = ids()
      view.copy(nil)
      let version = view.projection.session.revision
      let malformed = Data(#"{"version":3,"slice":{}}"#.utf8)
      precondition(view.projection.pasteSlice(malformed, in: view.textStorage!, range: view.selectedRange()) == nil)
      precondition(view.projection.session.revision == version)
      view.paste(nil)
      let pasted = ids()
      precondition(view.projection.session.revision == version + 1 && view.string == "One\nTwo")
      precondition(Set(original).isDisjoint(with: pasted))
      precondition(view.performSemanticUndo() && ids() == original)
      precondition(view.performSemanticRedo() && ids() == pasted)
    }
    run(nil, "8. Alpha\n9. Beta\n10. Gamma", 5) { view in
      @MainActor func ids() -> [String] {
        view.projection.publication(in: view.textStorage!).nativeBlocks.blocks.map(\.id)
      }
      let original = ids()
      enter(view)
      let split = ids()
      precondition(view.string == "8. Al\n9. pha\n10. Beta\n11. Gamma")
      precondition(split.count == 4 && [split[0], split[2], split[3]] == original)
      precondition(view.projection.session.projection.node(forID: split[1]) != nil)
      precondition(view.performSemanticUndo() && ids() == original)
      precondition(view.performSemanticRedo() && ids() == split)
      view.setSelectedRange(NSRange(location: 5, length: 0))
      view.deleteForward(nil)
      precondition(ids() == original && view.string == "8. Alpha\n9. Beta\n10. Gamma")
      precondition(view.performSemanticUndo() && ids() == split)
    }
    run(nil, "• Alp\u{2028}ha\n• Beta", 7) { view in
      enter(view)
      precondition(view.string == "• Alp\u{2028}h\n• a\n• Beta" && view.selectedRange().location == 10)
      precondition(view.performSemanticUndo() && view.string == "• Alp\u{2028}ha\n• Beta")
    }
    run(nil, "• Parent\n• Alp\u{2028}ha", 16) { view in
      view.insertTab(nil)
      precondition(view.string == "• Parent\n  • Alp\u{2028}ha" && view.selectedRange().location == 18)
      view.insertBacktab(nil)
      precondition(view.string == "• Parent\n• Alp\u{2028}ha" && view.selectedRange().location == 16)
    }
    run("L01", "1. Alpha\n2. Beta\n3. Gamma", 5, 0, nil, enter)
    run("L02", "• Alpha\n• Beta", 10, 0, nil, back)
    run("L03", "• Alpha\n  • \n• Beta", 12, 0, nil, enter)
    run("L04", "• Alpha\n  • Beta", 12, 0, nil, back)
    run("L05", "• Alpha\n• Beta", 3, 2, nil, enter)
    run("L07", "• Alpha\n• Beta", 7) { $0.deleteForward(nil) }
    run("L09", "1. Alpha\n2. Beta", 5) { enter($0); $0.undo(nil) }
    run("L11", "• Alpha\n• Beta", 5) { $0.doCommand(by: #selector(NSResponder.insertLineBreak(_:))) }
    run("L11-return", "• Alp\u{2028}ha\n• Beta", 7, 0, nil, enter)
    run("L11-indent", "• Parent\n• Alp\u{2028}ha", 16) { $0.insertTab(nil) }
    run("L11-lift", "• Parent\n  • Alp\u{2028}ha", 18) { $0.insertBacktab(nil) }
    run("L02-second", "• Alpha\n• Beta", 10) { back($0); back($0) }
    for stage in ["split", "undo", "redo"] {
      run("L09-\(stage)", "9. Alpha\n10. Beta", 4, 2) { view in
        enter(view)
        if stage != "split" { view.undo(nil) }
        if stage == "redo" { view.redo(nil) }
      }
    }
    run("L05-nested", "• Parent\n  9. Alpha\n  10. Beta\n• End", 15, 2, nil, enter)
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
    func type(_ value: String, in view: ListTextView) {
      for char in value { view.insertText(String(char), replacementRange: view.selectedRange()) }
    }
    for (literal, mark) in [("**hey**", "bold"), ("*hey*", "italic"), ("~~hey~~", "strike")] {
      run(mark == "bold" ? "A26" : nil, "Prior\n", 6) { view in
        type(literal, in: view)
        @MainActor func verify(_ converted: Bool) {
          let snapshot = view.projection.publication(in: view.textStorage!)
          precondition(snapshot.body == "Prior\n" + (converted ? "hey" : literal))
          precondition(snapshot.runs == (converted ? [RichRun(kind: mark, start: 6, length: 3, value: "1")] : []))
          precondition(view.selectedRange() == NSRange(location: snapshot.body.utf16.count, length: 0))
        }
        verify(true)
        back(view)
        verify(false)
        view.undo(nil)
        verify(true)
        view.redo(nil)
        verify(false)
      }
    }
    for moved in [true, false] {
      run(nil, "Prior\n", 6) { view in
        type("**hey**", in: view)
        if moved {
          view.setSelectedRange(NSRange(location: 7, length: 0))
          view.setSelectedRange(NSRange(location: 9, length: 0))
        } else {
          type("!", in: view)
          back(view)
        }
        back(view)
        precondition(view.string == "Prior\nhe")
      }
    }
    run("A27", "abcdef", 0, 0, "heading", back)
    run("code2", "foo", 3, 0, "fence") { enter($0); enter($0) }
    run("code3", "foo", 3, 0, "fence") { enter($0); enter($0); enter($0) }
  }
}
