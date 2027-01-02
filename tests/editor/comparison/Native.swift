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

    // Semantic editing regression acceptance checks (P0/P1 cutover).
    // 1. Populated code with auto-indent: triple-Return exits cleanly; Undo/Redo restores.
    run(nil, "fn main() {\n    println!(\"hi\");", 31, 0, "fence") { view in
      enter(view)
      precondition(HaruBlockSentinel.logicalString(of: view.textStorage!) == "fn main() {\n    println!(\"hi\");\n    ")
      enter(view)
      precondition(HaruBlockSentinel.logicalString(of: view.textStorage!) == "fn main() {\n    println!(\"hi\");\n\n    ")
      enter(view)
      precondition(HaruBlockSentinel.logicalString(of: view.textStorage!) == "fn main() {\n    println!(\"hi\");\n")
      precondition(view.typingAttributes[RichRun.key("fence")] == nil)
      precondition(view.performSemanticUndo())
      precondition(HaruBlockSentinel.logicalString(of: view.textStorage!) == "fn main() {\n    println!(\"hi\");\n\n    ")
      precondition(view.performSemanticRedo())
      precondition(HaruBlockSentinel.logicalString(of: view.textStorage!) == "fn main() {\n    println!(\"hi\");\n")
      // Backspace re-entry after exit returns to end of code without losing content.
      back(view)
      precondition(HaruBlockSentinel.logicalString(of: view.textStorage!) == "fn main() {\n    println!(\"hi\");")
    }
    // 2. Deliberate user-typed whitespace is NOT treated as disposable auto-indent.
    run(nil, "let v = 1", 9, 0, "fence") { view in
      enter(view)
      view.insertText("  ", replacementRange: NSRange(location: NSNotFound, length: 0))
      enter(view)
      enter(view)
      precondition(view.typingAttributes[RichRun.key("fence")] as? String == "swift")
    }
    // 3. Interior blank lines stay inside source; Shift-Return always stays inside.
    run(nil, "line1\n\nline3", 6, 0, "fence") { view in
      enter(view)
      precondition(HaruBlockSentinel.logicalString(of: view.textStorage!) == "line1\n\n\nline3")
      precondition(view.textStorage!.attribute(RichRun.key("fence"), at: 6, effectiveRange: nil) as? String == "swift")
    }
    run(nil, "let x = 1\n\n", 11, 0, "fence") { view in
      view.doCommand(by: #selector(NSResponder.insertLineBreak(_:)))
      precondition(HaruBlockSentinel.logicalString(of: view.textStorage!) == "let x = 1\n\n\n")
      precondition(view.typingAttributes[RichRun.key("fence")] as? String == "swift")
    }
    // 4. Mid-document code triple-Return exits cleanly before following prose.
    run(nil, "let a = 1\nFollowing", 9) { view in
      view.loadRich("let a = 1\nFollowing", runs: [RichRun(kind: "fence", start: 0, length: 10, value: "swift")], embeds: [])
      view.setSelectedRange(NSRange(location: 9, length: 0))
      enter(view); enter(view); enter(view)
      precondition(HaruBlockSentinel.logicalString(of: view.textStorage!) == "let a = 1\n\nFollowing")
      precondition(view.selectedRange() == NSRange(location: 10, length: 0))
      precondition(view.typingAttributes[RichRun.key("fence")] == nil)
    }
    // 5. Mermaid & LaTeX source blocks use identical triple-Return exit and render preview.
    for (lang, src) in [("mermaid-source", "graph LR\nA --> B"), ("latex-source", #"E = mc^2"#)] {
      run(nil, src, src.utf16.count) { view in
        view.loadRich(src, runs: [RichRun(kind: "fence", start: 0, length: src.utf16.count, value: lang)], embeds: [])
        view.setSelectedRange(NSRange(location: src.utf16.count, length: 0))
        enter(view)
        precondition(WritingObject.read(view.textStorage!, at: 0) == nil)
        enter(view)
        precondition(WritingObject.read(view.textStorage!, at: 0) == nil)
        enter(view)
        let restored = WritingObject.read(view.textStorage!, at: 0)
        precondition(restored?.0.source == src)
        precondition(view.typingAttributes[RichRun.key("fence")] == nil)
      }
    }
    // 6. Callout & blockquote exit on 2nd Return at EOF and mid-document identically.
    for quoteVal in ["NOTE", "1"] {
      for trailing in ["", "\nNext"] {
        let body = "Hello" + trailing
        let runLen = trailing.isEmpty ? 5 : 6
        run(nil, body, 5) { view in
          view.loadRich(body, runs: [RichRun(kind: "quote", start: 0, length: runLen, value: quoteVal)], embeds: [])
          view.setSelectedRange(NSRange(location: 5, length: 0))
          enter(view)
          precondition(view.typingAttributes[RichRun.key("quote")] != nil, "1st Return must stay inside \(quoteVal)")
          enter(view)
          precondition(view.typingAttributes[RichRun.key("quote")] == nil, "2nd Return must exit \(quoteVal) (trailing=\(trailing.debugDescription))")
        }
      }
    }
    // 7. Cmd-Return inside code exits without triggering submitDraft.
    run(nil, "let q = 1", 9, 0, "fence") { view in
      var submitted = false
      view.submitDraft = { submitted = true }
      let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: 0, windowNumber: view.window!.windowNumber, context: nil,
        characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
      precondition(view.performKeyEquivalent(with: ev))
      precondition(!submitted, "Cmd-Return inside code must not submit draft")
      precondition(view.typingAttributes[RichRun.key("fence")] == nil)
    }
    // 8. N01 & N02: Typing replaces selected object; arrow navigation does not mutate content.
    run(nil, "Tail", 0) { view in
      let img = HaruEmbedAttachment(embedID: "n01-native", kindRaw: "image")
      precondition(view.insertEmbeds([img]))
      view.setSelectedRange(NSRange(location: 0, length: 1))
      let beforeNav = HaruBlockSentinel.logicalString(of: view.textStorage!)
      let revBefore = view.documentRevision
      view.doCommand(by: #selector(NSResponder.moveLeft(_:)))
      precondition(HaruBlockSentinel.logicalString(of: view.textStorage!) == beforeNav)
      precondition(view.documentRevision == revBefore)
      view.setSelectedRange(NSRange(location: 0, length: 1))
      view.insertText("X", replacementRange: NSRange(location: NSNotFound, length: 0))
      precondition(HaruBlockSentinel.logicalString(of: view.textStorage!) == "X\nTail")
      precondition(view.selectedRange() == NSRange(location: 1, length: 0))
    }
    // 9. Non-table 0xFFFC payload classification in BlockDropResolver.
    do {
      let s = NSMutableAttributedString(string: "\u{fffc}\n\u{fffc}\n")
      s.addAttribute(RichRun.key("payload"), value: "\"E = mc^2\"", range: NSRange(location: 0, length: 1))
      s.addAttribute(RichRun.key("math"), value: "tex", range: NSRange(location: 0, length: 1))
      s.addAttribute(RichRun.key("payload"), value: "\"graph LR\"", range: NSRange(location: 2, length: 1))
      precondition(BlockDropResolver.structuralBlock(at: 0, in: s, logicalLength: s.length)?.kind == .equation)
      precondition(BlockDropResolver.structuralBlock(at: 2, in: s, logicalLength: s.length)?.kind == .diagram)
    }
    // 10. H01, H03, H05: Heading shortcut reversal, first typed H1 character, and uniform Backspace join.
    run(nil, "Prior\n#", 7) { view in
      view.insertText(" ", replacementRange: view.selectedRange())
      back(view)
      precondition(HaruBlockSentinel.logicalString(of: view.textStorage!) == "Prior\n# ",
        "H01: Immediate Backspace after `# ` must restore literal trigger without eating prior newline, got \(HaruBlockSentinel.logicalString(of: view.textStorage!).debugDescription)")
    }
    run(nil, "Prior\n#", 7) { view in
      view.insertText(" ", replacementRange: view.selectedRange())
      view.insertText("A", replacementRange: view.selectedRange())
      let snap = view.projection.publication(in: view.textStorage!)
      precondition(snap.body == "Prior\nA", "H03 body mismatch: \(snap.body.debugDescription)")
      precondition(snap.runs.contains(where: { $0.kind == "heading" && $0.start == 6 && $0.length == 1 }),
        "H03: First typed letter after `# ` must belong to H1, got runs \(snap.runs)")
    }
    run(nil, "Prior\nTitle", 6) { view in
      view.loadRich("Prior\nTitle", runs: [RichRun(kind: "heading", start: 6, length: 5, value: "1")], embeds: [])
      view.setSelectedRange(NSRange(location: 6, length: 0))
      back(view)
      let snap = view.projection.publication(in: view.textStorage!)
      precondition(snap.body == "PriorTitle" && view.selectedRange() == NSRange(location: 5, length: 0))
      precondition(!snap.runs.contains(where: { $0.kind == "heading" }),
        "H05: Joining H1 into preceding prose must not leave a half-heading paragraph: \(snap.runs)")
    }
    // 11. A22: Rectangular table paste (tile 1x2 over 2x2, clip 3x3 over 2x2 without mutating neighbors).
    do {
      let base = HaruTableBlock(
        alignments: [.left, .left, .left],
        header: HaruTableRow([HaruTableCell("H0"), HaruTableCell("H1"), HaruTableCell("H2")]),
        rows: [
          HaruTableRow([HaruTableCell("R1C0"), HaruTableCell("R1C1"), HaruTableCell("R1C2")]),
          HaruTableRow([HaruTableCell("R2C0"), HaruTableCell("R2C1"), HaruTableCell("R2C2")]),
        ]
      )
      let tiled = base.pastingCells([[HaruTableCell("X"), HaruTableCell("Y")]], into: (minRow: 1, maxRow: 2, minCol: 0, maxCol: 1))
      precondition(tiled.rows[0].cells.map(\.text) == ["X", "Y", "R1C2"])
      precondition(tiled.rows[1].cells.map(\.text) == ["X", "Y", "R2C2"])
      let clipped = base.pastingCells([
        [HaruTableCell("A"), HaruTableCell("B"), HaruTableCell("C")],
        [HaruTableCell("D"), HaruTableCell("E"), HaruTableCell("F")],
        [HaruTableCell("G"), HaruTableCell("H"), HaruTableCell("I")],
      ], into: (minRow: 1, maxRow: 2, minCol: 0, maxCol: 1))
      precondition(clipped.totalRowCount == 3 && clipped.columnCount == 3)
      precondition(clipped.rows[0].cells.map(\.text) == ["A", "B", "R1C2"])
      precondition(clipped.rows[1].cells.map(\.text) == ["D", "E", "R2C2"])
    }
    // 12. A17: Clipboard equivalence across 32,767 / 32,768 / 32,769 UTF-16 boundary.
    for size in [32_767, 32_768, 32_769] {
      let body = String(repeating: "a", count: size)
      run(nil, body, 0, size, "bold") { view in
        view.copy(nil)
        view.loadRich("", runs: [], embeds: [])
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.paste(nil)
        let snap = view.projection.publication(in: view.textStorage!)
        precondition(snap.body.utf16.count == size, "Clipboard size mismatch at \(size): got \(snap.body.utf16.count)")
        precondition(snap.runs.contains(where: { $0.kind == "bold" && $0.start == 0 && $0.length == size }),
          "Clipboard lost bold mark across \(size) UTF-16 boundary")
      }
    }
    // 13. EditorInputContext & BlockLayoutDescriptor consistency.
    run(nil, "let x = 1\nlet y = 2", 0, 0, "fence") { view in
      let ctx = EditorInputContext.resolve(in: view.textStorage!, selection: NSRange(location: 0, length: 0), projection: view.projection)
      precondition(ctx.kind == .code && ctx.returnPolicy == .source(exitAfterTrailingBreaks: 2))
      let desc = view.geometry.blockLayoutDescriptor(for: NSRange(location: 0, length: 19), nodeID: "code-1", ensureLayout: true)
      precondition(desc != nil && desc!.logicalLines.count == 2 && desc!.outerBounds.height > 0)
    }
  }
}
