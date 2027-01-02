import AppKit

@main
struct Lists {
  @MainActor static func makeTextKit2ListTextView(frame: NSRect) -> ListTextView {
    let view = NativeTextSystem.makeEditor()
    view.frame = frame
    return view
  }

  @MainActor static func main() {
    _ = NSApplication.shared
    runAuditRegressions()
    runStructuralClipboardTests()
    do {
      let view = NativeTextSystem.makeEditor()
      view.notePublishedRevision(13, durableRevision: 12)
      view.realignAfterWriteFailure(attemptedRevision: 12, durableRevision: 11)
      precondition(view.acceptedRevision == 13)
      view.notePublishedRevision(13, durableRevision: 11)
      view.realignAfterWriteFailure(attemptedRevision: 13, durableRevision: 11)
      precondition(view.acceptedRevision == 13 && view.knownDurableRevision == 12)
      view.realignAfterWriteFailure(attemptedRevision: 13, durableRevision: 12)
      precondition(view.acceptedRevision == 12)
    }
    do {
      let text = NSMutableAttributedString(string: "a\nb\nc\nd\ne\nf")
      text.addAttribute(RichRun.key("fence"), value: "swift", range: NSRange(location: 2, length: 5))
      let blocks = BlockDropResolver.visualBlocks(in: text, logicalLength: text.length)
      for pos in 0..<text.length {
        let candidates = BlockDropResolver.visualBlocks(in: text, logicalLength: text.length,
          visibleRange: NSRange(location: pos, length: 1))
        precondition(candidates == blocks.filter { NSLocationInRange(pos, $0.range) })
      }
    }
    checkAttachmentLayout()
    let focusText = NSAttributedString(string: "body")
    precondition(EditorKeyboard.shouldTraverseFocus(in: NSAttributedString(string: ""),
      selection: NSRange(location: 0, length: 0), backwards: false))
    precondition(EditorKeyboard.shouldTraverseFocus(in: NSAttributedString(string: ""),
      selection: NSRange(location: 0, length: 0), backwards: true))
    precondition(EditorKeyboard.shouldTraverseFocus(in: focusText,
      selection: NSRange(location: 0, length: 0), backwards: true))
    let firstListText = NSAttributedString(string: "• title")
    precondition(EditorKeyboard.shouldTraverseFocus(in: firstListText,
      selection: NSRange(location: 2, length: 0), backwards: true))
    precondition(EditorKeyboard.shouldTraverseFocus(in: focusText,
      selection: NSRange(location: 4, length: 0), backwards: false))
    precondition(!EditorKeyboard.shouldTraverseFocus(in: focusText,
      selection: NSRange(location: 2, length: 0), backwards: false))
    precondition(!EditorKeyboard.shouldTraverseFocus(in: focusText,
      selection: NSRange(location: 0, length: 1), backwards: true))
    let slashText = "hello\nthere" as NSString
    precondition(EditorKeyboard.isSlashTriggerBoundary(in: slashText, at: 0))
    precondition(EditorKeyboard.isSlashTriggerBoundary(in: slashText, at: 6))
    precondition(!EditorKeyboard.isSlashTriggerBoundary(in: slashText, at: 2))
    precondition(EditorKeyboard.isSlashTriggerBoundary(in: "hello there" as NSString, at: 6))
    precondition(EditorKeyboard.isSlashTriggerBoundary(in: "hello\u{00a0}there" as NSString, at: 6))
    let view = NativeTextSystem.makeEditor()
    view.isRichText = false
    view.baseFont = .systemFont(ofSize: 16)
    view.isAutomaticDashSubstitutionEnabled = false
    func reset(_ text: String, after prefix: String? = nil) {
      view.string = text
      view.setSelectedRange(NSRange(location: (prefix ?? text).utf16.count, length: 0))
    }
    func type(_ text: String) {
      view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    func expect(_ text: String, line: UInt = #line) {
      precondition(
        view.string == text,
        "Line \(line) got \(view.string.debugDescription), expected \(text.debugDescription)")
    }
    reset("")
    precondition(view.isEmptyLine(at: 0))
    reset("🌱abc\n\n \n", after: "🌱abc\n")
    for offset in 0...9 {
      precondition(view.isEmptyLine(at: offset) == (offset == 6 || offset == 9))
    }
    type("x")
    precondition(!view.isEmptyLine(at: 6))
    view.deleteBackward(nil)
    precondition(view.isEmptyLine(at: 6))
    reset("🌱e\u{301} É")
    view.navigate("é", first: true)
    precondition(view.selectedRange() == NSRange(location: 2, length: 2))
    view.navigate("é")
    precondition(view.selectedRange() == NSRange(location: 5, length: 1))
    view.navigate("é", backward: true)
    precondition(view.selectedRange() == NSRange(location: 2, length: 2))
    reset("x^2")
    view.setSelectedRange(NSRange(location: 0, length: 3))
    precondition(view.performEdit("notation"))
    expect("x²")
    reset("")
    precondition(view.performEdit("embed", target: "haru-notes://note/test", label: "Note"))
    precondition(Writing.sections(view.string).first?.parts.first?.note == "test")
    do {
    precondition(view.toggleDisclosure(at: 0) == false)
    reset("a\nsecret\n\nb")
    let storage = view.textStorage!
    storage.addAttribute(SectionEditing.attributeKey,
      value: SectionEditing.title(id: "s1", depth: 0).runValue,
      range: NSRange(location: 1, length: 1))
    storage.addAttribute(SectionEditing.attributeKey,
      value: SectionEditing.body(depth: 1).runValue,
      range: NSRange(location: 2, length: 9))
    view.setSelectedRange(NSRange(location: 0, length: 0))
    precondition(view.toggleDisclosure(at: 0))
    precondition(view.folds.count == 1)
    let manager = view.textLayoutManager!.textContentManager!
    func starts() -> [Int] {
      var offsets = [Int]()
      manager.enumerateTextElements(from: manager.documentRange.location, options: []) { element in
        if let range = element.elementRange {
          offsets.append(manager.offset(from: manager.documentRange.location, to: range.location))
        }
        return true
      }
      return offsets
    }
    precondition(starts() == [0], "Unexpected folded offsets \(starts())")
    expect("a\nsecret\n\nb")
    view.navigate("secret", first: true)
    precondition(starts() == [0, 2, 9, 10])
    // Independently collapsed nested sections retain child state when the
    // parent is reopened.
    reset("intro\nA\nA body\nB\nB body")
    let nested = view.textStorage!
    nested.addAttribute(SectionEditing.attributeKey,
      value: SectionEditing.title(id: "A", depth: 0).runValue,
      range: NSRange(location: 7, length: 1))
    nested.addAttribute(SectionEditing.attributeKey,
      value: SectionEditing.body(depth: 1).runValue,
      range: NSRange(location: 8, length: 7))
    nested.addAttribute(SectionEditing.attributeKey,
      value: SectionEditing.title(id: "B", depth: 0).runValue,
      range: NSRange(location: 16, length: 1))
    nested.addAttribute(SectionEditing.attributeKey,
      value: SectionEditing.body(depth: 1).runValue,
      range: NSRange(location: 17, length: 6))
    view.setSelectedRange(NSRange(location: 6, length: 0))
    precondition(view.toggleDisclosure(at: 6))
    view.setSelectedRange(NSRange(location: 15, length: 0))
    precondition(view.toggleDisclosure(at: 15))
    precondition(view.folds.count == 2)
    view.setSelectedRange(NSRange(location: 0, length: 0))
    type("X")
    precondition(Set(view.folds.keys) == [7, 16])
    view.setSelectedRange(NSRange(location: 0, length: 0))
    precondition(!view.shouldChangeText(in: NSRange(location: 9, length: 0), replacementString: "z"))
    precondition(view.folds.count == 1)
    }
    reset("")
    precondition(view.performEdit("formula"))
    precondition(
      Writing.sections(view.string).first?.parts.first?.math?.contains("<mfrac>") == true)
    let enter = #selector(NSResponder.insertNewline(_:))
    for trigger in ["-", "+", "*"] {
      reset("한글 🌱\n" + trigger)
      type(" ")
      expect("한글 🌱\n• ")
      type("하루")
      view.doCommand(by: enter)
      expect("한글 🌱\n• 하루\n• ")
      view.doCommand(by: enter)
      expect("한글 🌱\n• 하루\n")
    }
    reset("9. 🌱한글\n10. next\n1. restart", after: "9. 🌱")
    view.doCommand(by: enter)
    expect("9. 🌱\n10. 한글\n11. next\n1. restart")
    type("a")
    expect("9. 🌱\n10. a한글\n11. next\n1. restart")
    reset("2)")
    type(" ")
    expect("2. ")
    view.doCommand(by: #selector(NSResponder.insertTab(_:)))
    expect("  2. ")
    view.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
    expect("2. ")
    view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
    expect("")
    type("-")
    type(" ")
    type("[x]")
    type(" ")
    type("done")
    view.doCommand(by: enter)
    expect("- [x] done\n- [ ] ")
    reset("a -")
    type(" ")
    expect("a - ")
    reset("")
    type("- pasted\n* untouched")
    expect("- pasted\n* untouched")
    reset("• existing", after: "• ")
    view.doCommand(by: enter)
    expect("• \n• existing")
    reset("1. alpha\n2. beta\n  • child\n3. gamma", after: "1. alpha\n2. beta")
    view.doCommand(by: #selector(NSResponder.insertTab(_:)))
    expect("1. alpha\n  1. beta\n    • child\n2. gamma")
    view.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
    expect("1. alpha\n2. beta\n  • child\n3. gamma")
    reset("1. a\n2. b\n3. c")
    view.setSelectedRange(NSRange(location: 5, length: 5))
    view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
    expect("1. a\n2. c")
    reset("1. a\n2. b\n3. c")
    view.setSelectedRange(NSRange(location: 0, length: 5))
    view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
    expect("1. b\n2. c")
    reset("- [ ] buy")
    precondition(view.toggleCheck(at: 3))
    expect("- [x] buy")
    precondition(view.toggleCheck(at: 2))
    expect("- [ ] buy")
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 300), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.contentView = view
    window.makeFirstResponder(view)
    view.allowsUndo = true
    reset("1. apple\n2. pear", after: "1. apple")
    let undo = view.undoManager!
    undo.removeAllActions()
    undo.beginUndoGrouping()
    view.doCommand(by: enter)
    undo.endUndoGrouping()
    expect("1. apple\n2. \n3. pear")
    undo.undo()
    expect("1. apple\n2. pear")
    undo.redo()
    expect("1. apple\n2. \n3. pear")
    reset("## Title\n**Bold** *italics* ~~done~~ `code`")
    view.refreshFormatting()
    let storage = view.textStorage!
    func font(_ word: String) -> NSFont {
      storage.attribute(
        .font, at: (view.string as NSString).range(of: word).location, effectiveRange: nil)
        as! NSFont
    }
    let original = view.string
    let markers = Formatting.CaretMarkers(for: .notes)!
    let base = NSFont.systemFont(ofSize: 16)
    markers.update(storage, base: base, caret: 3)
    precondition(font("##").pointSize == 16)
    markers.update(storage, base: base, caret: 12)
    precondition(font("**").pointSize == 16 && view.string == original)
    if !UserDefaults.standard.bool(forKey: "HaruShowSyntax") {
      precondition(font("##").pointSize < 1)
      markers.update(storage, base: base, caret: nil)
      precondition(font("**").pointSize < 1)
    }
    precondition(font("Title").pointSize > 16)
    precondition(font("Bold").fontDescriptor.symbolicTraits.contains(.bold))
    precondition(font("italics").fontDescriptor.symbolicTraits.contains(.italic))
    precondition(font("code").fontDescriptor.symbolicTraits.contains(.monoSpace))
    precondition(
      storage.attribute(
        .strikethroughStyle, at: (view.string as NSString).range(of: "done").location,
        effectiveRange: nil) != nil)
    let board = Formatting.clipboardItem(storage)
    precondition(Formatting.read(board) == view.string)
    let rtf = board.data(forType: .rtf)!
    let html = board.data(forType: .html)!
    for (data, type) in [(rtf, NSPasteboard.PasteboardType.rtf), (html, .html)] {
      let board = NSPasteboardItem()
      board.setData(data, forType: type)
      guard let text = Formatting.read(board) else { fatalError("failed \(type) \(data.count)") }
      precondition(text.contains("**Bold**"), text)
    }
    let fenced = "🌱\n~~~typescript\nconst hello: string = \"한글\";\n~~~"
    reset(fenced)
    view.refreshFormatting()
    expect(fenced)
    for (word, color) in [("const", HaruSyntaxTheme.color(for: "keyword")), ("한글", HaruSyntaxTheme.color(for: "codeString"))] {
      let index = (fenced as NSString).range(of: word).location
      precondition(storage.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor == color)
    }
    reset("한글🌱")
    view.setParagraph("## ")
    expect("## 한글🌱")
    view.setParagraph("> ")
    expect("> 한글🌱")
    view.setParagraph("")
    view.setSelectedRange(NSRange(location: 0, length: 4))
    view.wrapSelection("**")
    expect("**한글🌱**")
    view.wrapSelection("**")
    expect("한글🌱")
    for action in WritingAction.inline where action.command == "wrap" {
      reset("한글🌱 tail")
      view.setSelectedRange(NSRange(location: 0, length: 4))
      precondition(view.performEdit("wrap", label: action.marker))
      expect(action.marker + "한글🌱" + action.marker + " tail")
      let selected = view.selectedRange()
      precondition(selected.length == 4)
      precondition(action.state(in: view.textStorage!, selection: selected) == .on, action.title)
      let all = NSRange(location: 0, length: view.textStorage!.length)
      precondition(action.state(in: view.textStorage!, selection: all) == .mixed)
      precondition(view.performEdit("wrap", label: action.marker))
      expect("한글🌱 tail")
    }
    reset("1. a")
    view.doCommand(by: #selector(NSResponder.insertLineBreak(_:)))
    type("b")
    view.doCommand(by: enter)
    expect("1. a\u{2028}b\n2. ")
    reset("• item")
    precondition(view.performEdit("paragraph", label: "1. "))
    expect("1. item")
    precondition(view.performEdit("paragraph", label: "1. "))
    expect("item")
    reset("-")
    view.setMarkedText(
      "ㅎ", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    precondition(view.hasMarkedText())
    precondition(!view.performEdit("table"))
    precondition(!view.performEdit("link", target: "https://example.org"))
    let composition = view.string
    view.loadProjection("Remote")
    expect(composition)
    type(" ")
    expect("- ")
    reset("• 한글🌱", after: "• 한글")
    view.loadProjection("• inserted\n• 한글🌱")
    precondition(view.selectedRange().location == "• inserted\n• 한글".utf16.count)
    reset("")
    undo.removeAllActions()
    undo.beginUndoGrouping()
    precondition(view.performEdit("table"))
    undo.endUndoGrouping()
    let initialTable = view.string
    undo.undo()
    expect("")
    undo.redo()
    expect(initialTable)
    view.setSelectedRange((initialTable as NSString).range(of: "Heading"))
    type("이름")
    view.doCommand(by: #selector(NSResponder.insertTab(_:)))
    type("Value")
    view.doCommand(by: enter)
    type("🌱")
    precondition(view.string.contains("| 이름 | Value |") && view.string.contains("🌱"), view.string)
    precondition(view.performEdit("column"))
    reset("~~~\n-")
    view.refreshFormatting()
    type(" ")
    type("hello")
    view.doCommand(by: enter)
    expect("~~~\n- hello\n")
    reset("한글🌱")
    view.setSelectedRange(NSRange(location: 0, length: 4))
    precondition(view.performEdit("link", target: "https://example.org"))
    expect("[한글🌱](https://example.org)")
    precondition(view.textStorage?.attribute(.link, at: 2, effectiveRange: nil) != nil)
    let styled = NSAttributedString(string: "공유 & 🌱", attributes: [
      .font: NSFont.boldSystemFont(ofSize: 15), .strikethroughStyle: 1,
      .link: URL(string: "https://example.org")!
    ])
    let expected = "[~~**공유 & 🌱**~~](https://example.org)"
    precondition(Formatting.markdown(styled) == expected)
    precondition(Formatting.markdown(html: Formatting.html(styled)) == expected)
    precondition(Formatting.markdown(html: Data("<i>한글</i><br>👩🏽‍💻".utf8)) == "*한글*\u{2028}👩🏽‍💻")
    precondition(Formatting.markdown(html: Data("<p>한글</p><p>👩🏽‍💻</p>".utf8)) == "한글\n👩🏽‍💻")
    let linkedHTML = Formatting.html(view.textStorage!)
    precondition(
      Formatting.markdown(html: linkedHTML) == view.string,
      String(decoding: linkedHTML, as: UTF8.self) + " result "
        + (Formatting.markdown(html: linkedHTML) ?? "nil"))
    precondition(Writing.statistics(view.string)?.words == 1)
    view.sourceMode = true
    reset("-")
    type(" ")
    expect("- ")
    view.sourceMode = false
    reset("하루 ")
    view.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    precondition(view.hasMarkedText())
    view.loadProjection("remote")
    expect("하루 ㅎ")
    type("한")
    expect("하루 한")
    let mixed = "한글 👩🏽‍💻 مرحبا"
    let selection = (mixed as NSString).range(of: "مرحبا")
    let updated = "앞 " + mixed
    let shifted = Writing.project(selection, from: mixed, to: updated)
    precondition((updated as NSString).substring(with: shifted) == "مرحبا")
    precondition(Writing.project(shifted, from: updated, to: "").length == 0)
    // Native TextKit 2 inline embeds: insert, track offsets, copy/paste, and delete atomically.
    view.isRichText = true
    view.makeAttachment = { id in HaruEmbedAttachment(embedID: id, title: "Test.png", kindRaw: "image") }
    reset("hello world", after: "hello ")
    view.insertEmbed(HaruEmbedAttachment(embedID: "att-1", title: "Test.png", kindRaw: "image"))
    precondition(view.string == "hello \n\u{fffc}\nworld")
    precondition(view.currentEmbeds().count == 1 && view.currentEmbeds()[0].0 == 7 && view.currentEmbeds()[0].1 == "att-1")
    // Typing before an embed shifts its offset automatically without expanding or corrupting it.
    view.setSelectedRange(NSRange(location: 0, length: 0))
    type("🌱 ")
    precondition(view.currentEmbeds().count == 1 && view.currentEmbeds()[0].0 == 10 && view.currentEmbeds()[0].1 == "att-1")
    // Copy and paste preserves the embed atomically.
    view.setSelectedRange(NSRange(location: 10, length: 1))
    // Exercise the production pasteboard item without replacing the user's clipboard.
    let copied = Formatting.clipboardItem(storage.attributedSubstring(from: view.selectedRange()))
    view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
    view.pasteText(Formatting.read(copied)!, from: copied)
    precondition(view.currentEmbeds().count == 2 && view.currentEmbeds()[1].1 == "att-1")
    // Deleting the embed removes only the single anchor character.
    view.setSelectedRange(NSRange(location: 10, length: 1))
    view.deleteBackward(nil)
    precondition(view.currentEmbeds().count == 1 && view.currentEmbeds()[0].1 == "att-1")

    // Smart URL paste over selected ordinary text turns selection into a link.
    let urlItem = NSPasteboardItem()
    urlItem.setString("https://developer.apple.com/documentation", forType: .string)
    precondition(
      Formatting.read(urlItem, selectedText: "Apple Docs")
        == "[Apple Docs](https://developer.apple.com/documentation)")
    // Inside a fenced code block, URLs and HTML paste as literal plain text.
    precondition(
      Formatting.read(urlItem, selectedText: "Apple Docs", insideCodeBlock: true)
        == "https://developer.apple.com/documentation")

    // Invalid native data must fall through to the best external flavor.
    let invalid = NSPasteboardItem()
    invalid.setData(Data("[]".utf8), forType: Formatting.nativeFragmentType)
    invalid.setString("**safe**", forType: Formatting.standardMarkdown)
    invalid.setString("a\tb\nc\td", forType: Formatting.tsvType)
    precondition(Formatting.readNativeFragment(invalid) == nil)
    precondition(Formatting.read(invalid) == "**safe**")

    // Spreadsheet TSV paste converts to a Markdown table, and copying a table publishes TSV.
    let tsvItem = NSPasteboardItem()
    tsvItem.setString("Milestone\tStatus\nPrototype\tDone", forType: .string)
    let tableMD = Formatting.read(tsvItem)!
    precondition(tableMD == "| Milestone | Status |\n| --- | --- |\n| Prototype | Done |", tableMD)
    let tableBoard = Formatting.clipboardItem(NSAttributedString(string: tableMD))
    precondition(
      tableBoard.string(forType: Formatting.tsvType) == "Milestone\tStatus\nPrototype\tDone")

    // Cross-app Haru task fragment pastes into Notes editor as structured Markdown checklist.
    let taskFragJSON = #"{"version":1,"kind":"task-selection","projectName":"Release","tasks":[{"localId":"t1","title":"Ship build","completed":false,"children":[{"localId":"t2","title":"Run tests","completed":true}]}]}"#
    let fragItem = NSPasteboardItem()
    fragItem.setData(Data(taskFragJSON.utf8), forType: Formatting.fragmentType)
    let pastedTasks = Formatting.read(fragItem)!
    precondition(pastedTasks.contains("# Release") && pastedTasks.contains("- [ ] Ship build") && pastedTasks.contains("  - [x] Run tests"), pastedTasks)

    // Exercise the same edit and clipboard paths as a focused body editor.
    view.isRichText = true
    for kind in [Kind.tasks, .journal] {
      view.caretMarkers = Formatting.CaretMarkers(for: kind)
      func checkHidden(_ expected: String) {
        view.updateMarkers(focused: true, force: true)
        var visible = ""
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attrs, range, _ in
          if attrs[Formatting.syntax] as? Bool == true {
            precondition((attrs[.foregroundColor] as? NSColor)?.alphaComponent == 0)
            precondition((attrs[.font] as! NSFont).pointSize < 1)
          } else {
            visible += (view.string as NSString).substring(with: range)
          }
        }
        precondition(visible == expected, visible)
      }
      reset("")
      for char in "**things**" { type(String(char)) }
      expect("**things**")
      checkHidden("things")
      precondition(font("things").fontDescriptor.symbolicTraits.contains(.bold))
      type(" after")
      checkHidden("things after")
      for (data, format) in [(rtf, NSPasteboard.PasteboardType.rtf), (html, .html)] {
        reset("")
        let item = NSPasteboardItem()
        item.setData(data, forType: format)
        view.pasteText(Formatting.read(item)!, from: item)
        view.setSelectedRange((view.string as NSString).range(of: "Bold"))
        view.updateMarkers(focused: true)
        precondition(font("**").pointSize < 1)
        precondition(font("Bold").fontDescriptor.symbolicTraits.contains(.bold))
      }
      let pasted = "## Title\n**things** *italic* [link](https://example.com)"
      for format in [NSPasteboard.PasteboardType.string, Formatting.standardMarkdown] {
        reset("🌱 old")
        view.setSelectedRange((view.string as NSString).range(of: "old"))
        let item = NSPasteboardItem()
        item.setString("\n" + pasted, forType: format)
        view.pasteText(Formatting.read(item)!, from: item)
        expect("🌱 \n" + pasted)
        for word in ["Title", "things", "link"] {
          view.setSelectedRange((view.string as NSString).range(of: word))
          checkHidden("🌱 \nTitle\nthings italic link")
        }
        precondition(font("Title").pointSize > 16)
        precondition(font("things").fontDescriptor.symbolicTraits.contains(.bold))
        precondition(font("italic").fontDescriptor.symbolicTraits.contains(.italic))
      }
    }

    // Link icons stay inside the text view bounds (never negative X) and do not underline the hidden `[` marker.
    view.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
    view.textContainer?.lineFragmentPadding = 0
    view.baseFont = .systemFont(ofSize: 15)
    view.string = "[Todoist](https://todoist.com)\nHello [Linear](https://linear.app)"
    view.refreshFormatting()
    view.textLayoutManager?.ensureLayout(for: view.textLayoutManager!.documentRange)
    let linkStorage = view.textStorage!
    let linkKern = Formatting.linkIconKern(for: view.baseFont!)
    let firstIcon = view.linkIconRect(at: 0, kern: linkKern, font: view.baseFont!)!
    precondition(firstIcon.minX >= 0, "Start-of-line link icon clipped off left edge: \(firstIcon)")
    precondition(firstIcon.maxX <= linkKern, "Link icon overflows kern gap: \(firstIcon) > \(linkKern)")
    precondition(linkStorage.attribute(.link, at: 0, effectiveRange: nil) == nil, "Hidden `[` should not carry .link underline")
    precondition((linkStorage.attribute(.link, at: 1, effectiveRange: nil) as? URL)?.absoluteString == "https://todoist.com")
    let secondIndex = (view.string as NSString).range(of: "[Linear]").location
    let secondIcon = view.linkIconRect(at: secondIndex, kern: linkKern, font: view.baseFont!)!
    precondition(secondIcon.minX > 30, "Mid-line link icon overlaps preceding text: \(secondIcon)")
    let exportedHTML = String(data: Formatting.html(linkStorage.attributedSubstring(from: NSRange(location: 0, length: 30))), encoding: .utf8)!
    precondition(exportedHTML.contains("<a href=\"https://todoist.com\">Todoist</a>"), exportedHTML)

    // Regression: HTML is preferred over RTF when both are present on the pasteboard,
    // tables use proportional fonts + tab stops, typography hierarchy is calibrated,
    // block spacing is non-doubled, and monospace never leaks into subsequent paragraphs.
    do {
      let richView = NativeTextSystem.makeEditor()
      richView.frame = NSRect(x: 0, y: 0, width: 680, height: 600)
      richView.baseFont = HaruDocumentTypography.bodyFont()
      richView.loadRich("", runs: [], embeds: [])

      let richHTML = """
        <h1>Planning</h1>
        <h2>Details</h2>
        <p>Body with <code>inline</code> code.</p>
        <table>
          <thead><tr><th>Concept</th><th>Implementation</th></tr></thead>
          <tbody>
            <tr><td>Anytime</td><td>Active tasks</td></tr>
            <tr><td>Tomorrow</td><td>Date shortcut</td></tr>
          </tbody>
        </table>
        <pre><button>Copy code</button><code class="language-swift">let value = 42</code></pre>
        <p>Following paragraph must not be monospaced.</p>
        """
      let conflictingRTF = NSAttributedString(
        string: "RTF fallback that should NOT win over HTML",
        attributes: [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)]
      ).rtf(from: NSRange(location: 0, length: 42), documentAttributes: [:])!
      let clip = NSPasteboardItem()
      clip.setData(conflictingRTF, forType: .rtf)
      clip.setData(Data(richHTML.utf8), forType: .html)

      let decoded = Formatting.read(clip)!
      precondition(!decoded.contains("RTF fallback"), "RTF improperly won over HTML: \(decoded)")
      precondition(!decoded.contains("Copy code"), "Button chrome leaked: \(decoded)")

      richView.pasteText(decoded, from: clip)
      let st = richView.textStorage!
      let ns = st.string as NSString

      func attrFont(_ needle: String) -> NSFont {
        let r = ns.range(of: needle)
        precondition(r.location != NSNotFound, "Missing '\(needle)' in '\(st.string)'")
        return st.attribute(.font, at: r.location, effectiveRange: nil) as! NSFont
      }
      func paraStyle(_ needle: String) -> NSParagraphStyle {
        let r = ns.range(of: needle)
        precondition(r.location != NSNotFound, "Missing '\(needle)'")
        return st.attribute(.paragraphStyle, at: r.location, effectiveRange: nil) as! NSParagraphStyle
      }

      // Typography hierarchy: H1 (21) > H2 (18) > Body (14.5) > Code (12)
      let h1Font = attrFont("Planning")
      let h2Font = attrFont("Details")
      let bodyFont = attrFont("Following paragraph")
      let codeFont = attrFont("let value = 42")
      let inlineCodeFont = attrFont("inline")

      precondition(h1Font.pointSize == 21, "H1 size \(h1Font.pointSize)")
      precondition(h2Font.pointSize == 18, "H2 size \(h2Font.pointSize)")
      precondition(bodyFont.pointSize == 14.5, "Body size \(bodyFont.pointSize)")
      precondition(codeFont.pointSize == 12, "Code block size \(codeFont.pointSize)")
      precondition(inlineCodeFont.pointSize == 14.5, "Inline code size \(inlineCodeFont.pointSize)")

      // First-class native HaruTableAttachment was installed for the pasted HTML table
      var pastedTableAttachment: HaruTableAttachment?
      st.enumerateAttribute(.attachment, in: NSRange(location: 0, length: st.length)) { val, _, _ in
        if let t = val as? HaruTableAttachment { pastedTableAttachment = t }
      }
      let tableAtt = pastedTableAttachment!
      precondition(tableAtt.table.columnCount == 2 && tableAtt.table.totalRowCount == 3)
      precondition(tableAtt.table.header.cells.map(\.markdown) == ["Concept", "Implementation"])
      precondition(tableAtt.table.cell(row: 1, col: 0).markdown == "Anytime")
      precondition(tableAtt.table.cell(row: 2, col: 1).markdown == "Date shortcut")

      // Two-pass layout: proportional column widths (narrow "Yes/No" column stays compact) &
      // wrapped rows expand uniformly across all cells in the row.
      let threeColGFM = """
        | Task | Condition | Actionable? |
        | :--- | :--- | :---: |
        | Implement feature | No blockers, active workflow with a long wrapped condition | **Yes** |
        | Publish release | Waiting for `testing` and [docs](https://example.com) | No |
        | 한글 작업 | 조건 확인 \\| 파이프 테스트 | Yes |
        """
      let parsed3 = HaruTableBlock.fromMarkdown(threeColGFM)!
      precondition(parsed3.columnCount == 3 && parsed3.totalRowCount == 4)
      precondition(parsed3.alignments == [.left, .left, .center])
      precondition(parsed3.cell(row: 3, col: 1).markdown == "조건 확인 | 파이프 테스트")
      // Semantic GFM round-trip invariant: parse(serialize(table)) == table
      precondition(HaruTableBlock.fromMarkdown(parsed3.toMarkdown()) == parsed3, "GFM round-trip mismatch")

      // Layout check at 588 pt width: narrow "Actionable?" column < wide "Condition" column
      let layoutEngine = HaruTableLayout()
      layoutEngine.compute(table: parsed3, availableWidth: 588, baseFont: HaruDocumentTypography.bodyFont())
      precondition(layoutEngine.columnWidths.count == 3)
      precondition(layoutEngine.columnWidths[1] > layoutEngine.columnWidths[2], "Proportional sizing failed: \(layoutEngine.columnWidths)")
      precondition(layoutEngine.rowHeights[1] >= HaruTableLayout.minRowHeight)
      // Resizing to narrower width reflows without misaligning rows
      let wideHeight = layoutEngine.totalHeight
      layoutEngine.compute(table: parsed3, availableWidth: 320, baseFont: HaruDocumentTypography.bodyFont())
      precondition(layoutEngine.totalHeight >= wideHeight, "Narrower width should wrap and expand row heights")

      // Reusing line measurements must agree with freshly wrapped Korean
      // and English cells at each width, including a reversal mid-drag.
      for width in stride(from: 590, through: 280, by: -5).map({ CGFloat($0) }) + [330, 510, 400] {
        let fresh = HaruTableLayout()
        for engine in [fresh, layoutEngine] {
          engine.compute(table: parsed3, availableWidth: width, baseFont: HaruDocumentTypography.bodyFont())
        }
        precondition(layoutEngine.rowHeights == fresh.rowHeights && layoutEngine.columnWidths == fresh.columnWidths,
          "Cached table layout diverged at \(width)")
      }

      // Structural operations: insert/delete/move row & column, align, rectangular TSV paste
      let mutated = parsed3
        .insertingRow(at: 4)
        .updatingCell(row: 4, col: 0, markdown: "New task")
        .movingRow(from: 4, to: 1)
        .insertingColumn(at: 3)
        .settingAlignment(.right, forColumn: 3)
        .deletingColumn(at: 3)
        .deletingRow(at: 1)
      precondition(mutated == parsed3, "Row/column insert+move+delete should restore original table")

      let tsvGrid = HaruTableBlock.fromTSV("Alpha\tBeta\nGamma\tDelta")!
      let expanded = parsed3.pastingGrid(tsvGrid, atRow: 3, col: 2)
      precondition(expanded.columnCount == 4 && expanded.totalRowCount == 5, "Rectangular paste did not expand table")
      precondition(expanded.cell(row: 4, col: 3).markdown == "Delta")

      // 1,000-row x 10-column stress test
      let stressHeader = HaruTableRow(strings: (1...10).map { "Col \($0)" })
      let stressRows = (1...1000).map { r in HaruTableRow(strings: (1...10).map { c in "R\(r)C\(c)" }) }
      let stressTable = HaruTableBlock(
        alignments: Array(repeating: .left, count: 10),
        header: stressHeader,
        rows: stressRows
      )
      let stressLayout = HaruTableLayout()
      stressLayout.compute(table: stressTable, availableWidth: 680, baseFont: HaruDocumentTypography.bodyFont())
      precondition(stressLayout.rowHeights.count == 1001 && stressLayout.columnWidths.count == 10)
      let vis = stressLayout.visibleRowRange(minY: 1000, maxY: 1600)
      precondition(vis.count > 0 && vis.count < 40, "Visible row binary search failed: \(vis)")

      // Multi-format clipboard copy from Haru preserves GFM Markdown, HTML, and TSV
      var tableLoc = NSNotFound
      st.enumerateAttribute(.attachment, in: NSRange(location: 0, length: st.length)) { val, range, _ in
        if val is HaruTableAttachment { tableLoc = range.location }
      }
      precondition(tableLoc != NSNotFound)
      let tableClip = Formatting.clipboardItem(st.attributedSubstring(from: NSRange(location: tableLoc, length: 1)))
      precondition(tableClip.string(forType: Formatting.standardMarkdown)?.contains("| Concept | Implementation |") == true)
      precondition(tableClip.string(forType: .string)?.contains("Concept\tImplementation") == true)
      precondition(tableClip.string(forType: Formatting.tsvType)?.contains("Anytime\tActive tasks") == true)
      precondition(String(data: tableClip.data(forType: .html) ?? Data(), encoding: .utf8)?.contains("<th>Concept</th>") == true)

      // Tree-sitter syntax highlighting applies foreground colors to Swift code blocks
      // without adding any persisted RichRun or changing font/background.
      let kwLoc = ns.range(of: "let value = 42").location
      let numLoc = ns.range(of: "42").location
      let kwColor = st.attribute(.foregroundColor, at: kwLoc, effectiveRange: nil) as? NSColor
      let numColor = st.attribute(.foregroundColor, at: numLoc, effectiveRange: nil) as? NSColor
      precondition(kwColor == HaruSyntaxTheme.color(for: "keyword"), "Swift keyword not highlighted")
      precondition(numColor == HaruSyntaxTheme.color(for: "codeNumber"), "Swift number not highlighted")
      precondition(st.attribute(.backgroundColor, at: kwLoc, effectiveRange: nil) == nil, "Code block must not use per-glyph .backgroundColor")

      // Dynamic gutter indent & 4-column tab stops
      let codeStyle = paraStyle("let value = 42")
      precondition(codeStyle.firstLineHeadIndent >= 48, "Code block missing gutter indent: \(codeStyle.firstLineHeadIndent)")
      precondition(!codeStyle.tabStops.isEmpty, "Code block missing 4-column tab stops")

      // Switching language to plain text clears obsolete syntax highlights without altering source text.
      let codeRange = ns.range(of: "let value = 42")
      richView.setCodeBlockLanguage("", in: codeRange)
      let plainColor = st.attribute(.foregroundColor, at: codeRange.location, effectiveRange: nil) as? NSColor
      precondition(plainColor == NSColor.labelColor, "Plain text code block should clear syntax highlights")
      richView.setCodeBlockLanguage("swift", in: codeRange)

      // No monospace contamination on trailing prose
      precondition(!bodyFont.fontDescriptor.symbolicTraits.contains(.monoSpace), "Monospace leaked into trailing paragraph!")
      precondition(codeFont.fontDescriptor.symbolicTraits.contains(.monoSpace), "Code block must be monospace!")
      precondition(inlineCodeFont.fontDescriptor.symbolicTraits.contains(.monoSpace), "Inline code must be monospace!")

      // Block vertical rhythm: first block has 0 space before, body has 16 pt space after,
      // and adjacent heading avoids additive gap doubling (H1 after=16, H2 before=24 -> H2 effective before=8).
      precondition(paraStyle("Planning").paragraphSpacingBefore == 0, "First block should have 0 spaceBefore")
      precondition(paraStyle("Planning").paragraphSpacing == 16, "H1 spaceAfter")
      precondition(paraStyle("Details").paragraphSpacingBefore == 8, "H2 spaceBefore should subtract H1 spaceAfter (24-16=8), got \(paraStyle("Details").paragraphSpacingBefore)")
      precondition(paraStyle("Following paragraph").paragraphSpacing == 16, "Body spaceAfter should be 16")

      // Inline code is not a slash command; selecting text and typing ` toggles inline code.
      precondition(EditorCommandRegistry.byID["code"] == nil, "Inline code must not be registered as a slash command")
      do {
        let wrapEditor = NativeTextSystem.makeEditor()
        wrapEditor.frame = NSRect(x: 0, y: 0, width: 520, height: 320)
        wrapEditor.isEditable = true
        wrapEditor.richEditing = true
        wrapEditor.syncTypography(base: HaruDocumentTypography.bodyFont())
        wrapEditor.loadRich("hello world\n• one\n• two\n1. first\n2. second\nquote line\ncode line", runs: [
          RichRun(kind: "quote", start: 42, length: 10, value: "1"),
          RichRun(kind: "fence", start: 53, length: 9, value: "swift"),
        ], embeds: [])
        let ws = wrapEditor.textStorage!
        let wns = ws.string as NSString
        // List inter-item spacing (unordered & ordered)
        let ulOne = ws.attribute(.paragraphStyle, at: wns.range(of: "• one").location, effectiveRange: nil) as! NSParagraphStyle
        let olFirst = ws.attribute(.paragraphStyle, at: wns.range(of: "1. first").location, effectiveRange: nil) as! NSParagraphStyle
        precondition(ulOne.paragraphSpacing == 7, "Unordered list item spacing \(ulOne.paragraphSpacing)")
        precondition(olFirst.paragraphSpacing == 7, "Ordered list item spacing \(olFirst.paragraphSpacing)")
        // Quote symmetric top & bottom padding
        let quoteStyle = ws.attribute(.paragraphStyle, at: wns.range(of: "quote line").location, effectiveRange: nil) as! NSParagraphStyle
        let metrics = HaruBlockLayoutMetrics.standard
        precondition(quoteStyle.paragraphSpacingBefore == metrics.quotePadding, "Quote top padding \(quoteStyle.paragraphSpacingBefore)")
        precondition(quoteStyle.paragraphSpacing == metrics.externalSpacing + metrics.quotePadding, "Quote bottom spacing \(quoteStyle.paragraphSpacing)")
        // Code block font is smaller (12pt), caret height matches smaller font, and card height stays >= 44pt
        let codeLoc = wns.range(of: "code line").location
        let bodyCaret = wrapEditor.caretSelectionRect(for: NSRange(location: 0, length: 0))!
        let codeCaret = wrapEditor.caretSelectionRect(for: NSRange(location: codeLoc, length: 0))!
        precondition(codeCaret.height < bodyCaret.height, "Code caret \(codeCaret.height) should be smaller than body caret \(bodyCaret.height)")
        let cardRect = wrapEditor.codeBlockCardRect(for: wns.range(of: "code line"), storage: ws, ensureLayout: true)!
        precondition(cardRect.height >= metrics.emptySourceMinHeight - 0.5, "Code card height \(cardRect.height) should remain >= \(metrics.emptySourceMinHeight)")
        // Selecting prose and typing ` toggles inline code on and off
        let wordRange = wns.range(of: "world")
        wrapEditor.setSelectedRange(wordRange)
        wrapEditor.insertText("`", replacementRange: wordRange)
        precondition(ws.attribute(RichRun.key("code"), at: wordRange.location, effectiveRange: nil) as? String == "1", "Typing ` over selection should apply inline code")
        let wrappedFont = ws.attribute(.font, at: wordRange.location, effectiveRange: nil) as! NSFont
        precondition(wrappedFont.pointSize == 14.5 && wrappedFont.fontDescriptor.symbolicTraits.contains(.monoSpace), "Inline code font should match regular 14.5pt size")
        wrapEditor.insertText("`", replacementRange: wrapEditor.selectedRange())
        precondition(ws.attribute(RichRun.key("code"), at: wordRange.location, effectiveRange: nil) == nil, "Typing ` again over inline code selection should toggle it off")
      }

      // Semantic HTML clipboard round-trip preserves headings, code blocks, and tables
      let roundTripHTML = String(data: Formatting.html(st), encoding: .utf8)!
      precondition(roundTripHTML.contains("<h1>Planning</h1>"), roundTripHTML)
      precondition(roundTripHTML.contains("<table>"), roundTripHTML)
      precondition(roundTripHTML.contains("<th>Concept</th>"), roundTripHTML)
      precondition(roundTripHTML.contains("<pre><code class=\"language-swift\">let value = 42</code></pre>"), roundTripHTML)
      precondition(roundTripHTML.contains("<code>inline</code>"), roundTripHTML)

      // Code-block Tab / Return / Shift+Tab preserve and adjust indentation
      richView.setSelectedRange(NSRange(location: codeRange.location, length: 0))
      richView.doCommand(by: #selector(NSResponder.insertTab(_:)))
      precondition(richView.string.contains("\tlet value = 42"), "Tab did not indent code block")
      let indentedEnd = (richView.string as NSString).range(of: "\tlet value = 42")
      richView.setSelectedRange(NSRange(location: NSMaxRange(indentedEnd), length: 0))
      richView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
      precondition(richView.string.contains("\tlet value = 42\n\t"), "Return did not preserve code indentation")
      richView.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
      precondition(!richView.string.contains("\tlet value = 42\n\t"), "Shift+Tab did not unindent code line")

      // VS Code clipboard metadata preserves language identifier
      let vsClip = NSPasteboardItem()
      vsClip.setData(Data("{\"mode\":\"rust\"}".utf8), forType: Formatting.vscodeDataType)
      vsClip.setString("fn demo() -> i32 { 1 }", forType: .string)
      precondition(Formatting.read(vsClip) == "```rust\nfn demo() -> i32 { 1 }\n```")

      // Cmd+A inside a code block selects code block source first, then entire document
      let updatedCodeRange = (richView.string as NSString).range(of: "\tlet value = 42")
      richView.setSelectedRange(NSRange(location: updatedCodeRange.location + 4, length: 0))
      richView.selectAll(nil)
      precondition(richView.selectedRange().length < (richView.string as NSString).length, "First Cmd+A should select only the code block")
      richView.selectAll(nil)
      precondition(richView.selectedRange().length == (richView.string as NSString).length, "Second Cmd+A should select whole document")

      // Toggling line numbers updates code-block gutter indent without altering source text
      HaruCodePresentation.showLineNumbers = false
      richView.refreshFormatting()
      let noGutterIndent = (st.attribute(.paragraphStyle, at: updatedCodeRange.location, effectiveRange: nil) as? NSParagraphStyle)?.firstLineHeadIndent ?? 0
      precondition(noGutterIndent == 14, "Expected 14 pt indent when line numbers are hidden, got \(noGutterIndent)")
      HaruCodePresentation.showLineNumbers = true
      richView.refreshFormatting()

      // GFM Callout (> [!NOTE]) tags Formatting.calloutKind without losing text
      let calloutDoc = RichDocument(body: "> [!NOTE]\n> Keep source literal.", runs: nil, embeds: [])
      let calloutAttr = calloutDoc.attributed()
      Formatting.paint(calloutAttr, base: HaruDocumentTypography.bodyFont())
      precondition(calloutAttr.attribute(Formatting.calloutKind, at: 0, effectiveRange: nil) as? String == "NOTE")

      // Incremental Tree-sitter sessions through the FFI match stateless highlighting
      // across edits, including UTF-16 offsets for emoji and Hangul source.
      let sessionID = "editor-regression-\(UUID().uuidString)"
      let baseSource = "let value = 42\nfunc demo() { print(\"한글 🌱\") }"
      HaruCodeHighlightCache.clear()
      let firstSpans = haruHighlightSessionParse(
        sessionId: sessionID, language: "swift", source: baseSource)
      let editedSource = "let value = 43\nfunc demo() {\n  // 한글 🌱\n  print(\"hello\")\n}"
      let sessionSpans = haruHighlightSessionParse(
        sessionId: sessionID, language: "swift", source: editedSource)
      let statelessSpans = haruHighlightCode(language: "swift", source: editedSource)
      precondition(!firstSpans.isEmpty && !sessionSpans.isEmpty)
      precondition(
        sessionSpans.map { "\($0.start):\($0.length):\($0.kind)" }
          == statelessSpans.map { "\($0.start):\($0.length):\($0.kind)" },
        "Incremental highlight diverged from stateless output")
      haruHighlightSessionClose(sessionId: sessionID)
      _ = HaruCodeHighlightCache.tokens(language: "swift", source: baseSource)
      precondition(
        HaruCodeHighlightCache.cachedTokens(language: "swift", source: baseSource) != nil)
      HaruCodeHighlightCache.clear()

      // Empty body paragraphs share body line metrics so the caret never changes
      // height because a paragraph happens to contain zero characters.
      let metricDoc = RichDocument(body: "Alpha\n\nBeta", runs: nil, embeds: []).attributed()
      Formatting.paint(metricDoc, base: HaruDocumentTypography.bodyFont())
      let metricText = metricDoc.string as NSString
      let emptyLoc = metricText.range(of: "\n\n").location + 1
      let bodyStyle = metricDoc.attribute(
        .paragraphStyle, at: metricText.range(of: "Alpha").location, effectiveRange: nil
      ) as! NSParagraphStyle
      let emptyStyle = metricDoc.attribute(.paragraphStyle, at: emptyLoc, effectiveRange: nil)
        as! NSParagraphStyle
      precondition(
        emptyStyle.minimumLineHeight == bodyStyle.minimumLineHeight,
        "Empty body line height \(emptyStyle.minimumLineHeight) != body \(bodyStyle.minimumLineHeight)")
      precondition(emptyStyle.maximumLineHeight == 0)
      precondition(emptyStyle.lineHeightMultiple == bodyStyle.lineHeightMultiple)

      // Placeholder is punctuation-free visual chrome: never stored as content.
      let placeholderView = NativeTextSystem.makeEditor()
      placeholderView.baseFont = HaruDocumentTypography.bodyFont()
      placeholderView.loadRich("", runs: [], embeds: [])
      placeholderView.placeholder = "Add details…"
      placeholderView.refreshFormatting()
      precondition(placeholderView.string.isEmpty && placeholderView.textStorage?.length == 0)

      // Return inside a code block always inserts a code newline, including on
      // empty lines. The inserted paragraph keeps code geometry and membership.
      let codeView = NativeTextSystem.makeEditor()
      codeView.baseFont = HaruDocumentTypography.bodyFont()
      codeView.loadRich("", runs: [], embeds: [])
      let codeSource = "let a = 1\nlet b = 2"
      let codeRuns = [RichRun(
        kind: "fence", start: 0, length: codeSource.utf16.count, value: "swift")]
      codeView.loadRich(codeSource, runs: codeRuns, embeds: [])
      codeView.setSelectedRange(NSRange(location: ("let a = 1" as NSString).length, length: 0))
      codeView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
      precondition(
        codeView.string == "let a = 1\n\nlet b = 2",
        "Return escaped or mangled code block: \(codeView.string.debugDescription)")
      let insertedAttrs = codeView.textStorage!.attributes(at: 9, effectiveRange: nil)
      precondition(insertedAttrs[RichRun.key("fence")] as? String == "swift")
      let insertedStyle = insertedAttrs[.paragraphStyle] as? NSParagraphStyle
      precondition((insertedStyle?.firstLineHeadIndent ?? 0) >= 48)
      let codeNewlineFont = insertedAttrs[.font] as? NSFont
      precondition(codeNewlineFont?.fontDescriptor.symbolicTraits.contains(.monoSpace) == true)

      // Entering a new code block by typing an opening fence establishes the
      // full code typing context, so the first glyph uses code typography.
      let fenceView = NativeTextSystem.makeEditor()
      fenceView.baseFont = HaruDocumentTypography.bodyFont()
      fenceView.loadRich("", runs: [], embeds: [])
      for ch in "```swift" {
        fenceView.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: 0))
      }
      fenceView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
      precondition(fenceView.string.isEmpty, "Opening fence remained in content: \(fenceView.string.debugDescription)")
      precondition(fenceView.typingAttributes[RichRun.key("fence")] as? String == "swift")
      fenceView.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
      precondition(fenceView.string == "x")
      let firstCharAttrs = fenceView.textStorage!.attributes(at: 0, effectiveRange: nil)
      precondition(firstCharAttrs[RichRun.key("fence")] as? String == "swift")
      let firstFont = firstCharAttrs[.font] as? NSFont
      precondition(firstFont?.fontDescriptor.symbolicTraits.contains(.monoSpace) == true)
      let firstStyle = firstCharAttrs[.paragraphStyle] as? NSParagraphStyle
      precondition((firstStyle?.firstLineHeadIndent ?? 0) >= 48)

      // Manual column resizing adjusts only the targeted column and allows
      // content width to exceed the viewport instead of squeezing siblings.
      let resizeLayout = HaruTableLayout()
      resizeLayout.compute(table: parsed3, availableWidth: 588, baseFont: HaruDocumentTypography.bodyFont())
      let initialWidths = resizeLayout.columnWidths
      resizeLayout.setManualWidth(initialWidths[0] + 140, forColumn: 0)
      resizeLayout.compute(table: parsed3, availableWidth: 588, baseFont: HaruDocumentTypography.bodyFont())
      precondition(resizeLayout.columnWidths[0] == initialWidths[0] + 140)
      precondition(resizeLayout.columnWidths[1] == initialWidths[1], "Resize squeezed column 2")
      precondition(resizeLayout.columnWidths[2] == initialWidths[2], "Resize squeezed column 3")
      precondition(
        resizeLayout.totalWidth == resizeLayout.columnWidths.reduce(0, +),
        "Content width diverged from resolved column widths")
    }

    // Table top-right menu must stay visible and hittable while moving from
    // the grid into the top rail, and when hovering the top rail directly.
    do {
      guard let tableBlock = HaruTableBlock.fromMarkdown("| A | B |\n| :--- | :--- |\n| 1 | 2 |\n| 3 | 4 |") else {
        preconditionFailure("Could not parse table fixture")
      }
      let attachment = HaruTableAttachment(
        table: tableBlock, baseFont: HaruDocumentTypography.bodyFont())
      let table = HaruTableView(attachment: attachment)
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 600, height: 280), styleMask: [.titled],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      let container = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 280))
      table.frame = NSRect(x: 0, y: 0, width: 600, height: 280)
      container.addSubview(table)
      window.contentView = container
      table.needsLayout = true
      table.layoutSubtreeIfNeeded()

      guard table.subviews.count == 1, let grid = table.subviews.first, !(grid is NSScrollView)
      else { preconditionFailure("A fitting table should mount just the grid") }
      func event(_ point: NSPoint, number: Int) -> NSEvent {
        let windowPoint = table.convert(point, to: nil)
        return NSEvent.mouseEvent(
          with: .mouseMoved, location: windowPoint, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber, context: nil, eventNumber: number,
          clickCount: 1, pressure: 0)!
      }
      precondition(!table.subviews.contains { $0 is NSButton }, "Offscreen controls should be lazy")
      let cellPoint = NSPoint(x: 120, y: HaruTableLayout.topRailHeight + 24)
      grid.mouseMoved(with: event(cellPoint, number: 1))
      guard let menuButton = table.subviews.compactMap({ $0 as? NSButton }).first(where: {
        $0.frame.minY < HaruTableLayout.topRailHeight && $0.frame.maxX > 500
      }) else { preconditionFailure("Table menu button missing after hover") }
      precondition(!menuButton.isHidden, "Menu button did not reveal on table cells")

      let buttonCenter = NSPoint(x: menuButton.frame.midX, y: menuButton.frame.midY)
      grid.mouseExited(with: event(buttonCenter, number: 2))
      precondition(!menuButton.isHidden, "Menu button hid when moving into the top rail")
      let hitPoint = table.convert(buttonCenter, to: table.superview)
      let hit = table.hitTest(hitPoint)
      precondition(hit is NSButton, "Top-right table menu is not hittable: \(String(describing: hit))")
      precondition(menuButton.target === table && menuButton.action != nil, "Menu action missing")
      table.mouseExited(with: event(NSPoint(x: -10, y: -10), number: 3))
      precondition(menuButton.isHidden, "Controls should hide after leaving the table")
      grid.mouseMoved(with: event(cellPoint, number: 4))
      precondition(!menuButton.isHidden && table.subviews.filter { $0 is NSButton }.count == 3,
        "Table controls should be reused on re-entry")
      table.beginEditing(cell: HaruTableCellPos(row: 1, col: 0))
      guard let scroll = table.subviews.compactMap({ $0 as? NSScrollView }).first,
        scroll.documentView === grid else { preconditionFailure("Editing lost the original table grid") }
      let responder = window.firstResponder
      table.frame.size.width = 320
      table.recomputeLayoutNow()
      precondition(responder is NSTextView && window.firstResponder === responder, "Resize lost cell focus")
      checkCellEditing(table, attachment: attachment, window: window)
      window.orderOut(nil)
    }

    print("PASS AppKit list shortcuts, IME composition, bidi selection, native embeds and commands")
  }

  @MainActor static func checkCellEditing(
    _ table: HaruTableView, attachment: HaruTableAttachment, window: NSWindow
  ) {
    let editor = window.firstResponder as! NSTextView
    var commits = 0
    attachment.onCommit = { [weak attachment] updated in
      commits += 1
      attachment?.table = updated
    }
    defer { attachment.onCommit = nil }
    let middle = HaruTableCellPos(row: 1, col: 0)
    let wrapped = String(repeating: "😅 e\u{301} abc ", count: 40)
    table.beginEditing(cell: middle, initialText: wrapped)
    let caret = NSRange(location: wrapped.utf16.count / 2, length: 0)
    for arrow in [#selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:))] {
      editor.setSelectedRange(caret)
      editor.doCommand(by: arrow)
      precondition(editor.string == wrapped && editor.selectedRange() != caret && commits == 0,
        "Wrapped arrow should move inside the cell")
    }
    table.beginEditing(cell: middle, initialText: "😅\nsecond")
    editor.setSelectedRange(NSRange(location: 0, length: 2))
    editor.doCommand(by: #selector(NSResponder.moveUp(_:)))
    precondition(editor.string == "😅\nsecond")
    editor.setSelectedRange(NSRange(location: 2, length: 0))
    editor.doCommand(by: #selector(NSResponder.moveUp(_:)))
    precondition(editor.string == "A", "UTF-16 caret before newline should move to header")
    editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
    precondition(editor.string == "😅\nsecond")
    let bold = RichRun.key("bold")
    let italic = RichRun.key("italic")
    let commandB = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
      timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "b",
      charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11)!
    for marked in [0, 1] {
      table.beginEditing(cell: middle, initialText: "ab")
      let storage = editor.textStorage!
      let both = NSRange(location: 0, length: 2)
      storage.addAttribute(bold, value: "1", range: NSRange(location: marked, length: 1))
      storage.addAttribute(italic, value: "1", range: both)
      editor.setSelectedRange(both)
      precondition(editor.performKeyEquivalent(with: commandB))
      for index in 0...1 {
        precondition(storage.attribute(bold, at: index, effectiveRange: nil) != nil)
        precondition(storage.attribute(italic, at: index, effectiveRange: nil) != nil)
      }
      editor.setSelectedRange(both)
      precondition(editor.performKeyEquivalent(with: commandB))
      for index in 0...1 {
        precondition(storage.attribute(bold, at: index, effectiveRange: nil) == nil)
      }
    }
    table.beginEditing(cell: middle, initialText: "a")
    precondition(editor.performKeyEquivalent(with: commandB))
    editor.insertText("b", replacementRange: editor.selectedRange())
    precondition(editor.textStorage!.attribute(bold, at: 1, effectiveRange: nil) != nil)
    let before = commits
    let board = attachment.editorBoard
    defer { board.releaseGlobally() }
    board.clearContents()
    board.setString("A\tB\r\n\r\nC\tD\r\n", forType: Formatting.tsvType)
    attachment.isEditable = false
    editor.paste(nil)
    precondition(editor.string == "ab" && commits == before)
    attachment.isEditable = true
    editor.paste(nil)
    precondition(window.firstResponder === table && commits == before + 1)
    precondition(attachment.table.cell(row: 2, col: 0).text.isEmpty)
    precondition(attachment.table.cell(row: 2, col: 1).text.isEmpty)
    precondition(attachment.table.cell(row: 3, col: 1).text == "D" && attachment.table.totalRowCount == 4)
    board.clearContents()
    board.setString("**X**", forType: .string)
    table.paste(nil)
    precondition(attachment.table.cell(row: 1, col: 0).text == "**X**" && commits == before + 2)
    board.clearContents()
    board.setString("1\t2\n\n3\t4\n", forType: .string)
    table.paste(nil)
    precondition(commits == before + 3 && attachment.table.cell(row: 3, col: 1).text == "4")
    precondition(attachment.table.cell(row: 2, col: 1).text.isEmpty)
    precondition(HaruTableBlock.fromTSV("A\n\nB\n") == [["A"], [""], ["B"]])
    precondition(HaruTableBlock.fromTSV("A\n\n") == [["A"], [""]])
    precondition(HaruTableBlock.fromTSV("A") == nil)
  }

  @MainActor static func runAuditRegressions() {
    // Repeated typing can reuse a root range only on the matching branch.
    do {
      let base = SemanticBlocks(body: "a\nb\nc", runs: [], embeds: [], previous: nil, edit: nil)
      func change(_ previous: SemanticBlocks, _ body: String, at offset: Int) -> SemanticBlocks {
        SemanticBlocks(body: body, runs: [], embeds: [], previous: previous,
          edit: EditorPositionMap(removed: NSRange(location: offset, length: 1), insertedLength: 1))
      }
      let first = change(base, "a\nx\nc", at: 2)
      let typed = try! SemanticDocumentV3.converting(first, previous: base,
        document: SemanticDocumentV3.converting(base))
      var second = change(first, "a\ny\nc", at: 2)
      let other = change(base, "z\nb\nc", at: 0)
      func check(_ blocks: SemanticBlocks, against previous: SemanticBlocks, _ document: SemanticDocumentV3) {
        let incremental = try! SemanticDocumentV3.converting(blocks, previous: previous, document: document)
        precondition(incremental == (try! SemanticDocumentV3.converting(blocks)))
      }
      check(second, against: first, typed)
      check(second, against: other, try! SemanticDocumentV3.converting(other))
      second.applyIdentity(.replace(removed: [first.blocks[2].id], inserted: ["new-tail"]), at: 4, from: first)
      precondition(second.blocks[2].id == "new-tail")
      check(second, against: first, typed)
    }

    // Regression 1: Table boundary preservation — never swallow following paragraphs as rows.
    do {
      let mdWithBlankLine = """
      | Col A | Col B |
      | --- | --- |
      | 1 | 2 |

      First paragraph after table.
      Second paragraph after table.
      Third paragraph after table.
      """
      guard let parsed = HaruTableBlock.fromMarkdown(mdWithBlankLine) else {
        preconditionFailure("Failed to parse table with trailing blank line")
      }
      precondition(parsed.rows.count == 1, "Table swallowed trailing paragraphs after blank line: \(parsed.rows.count)")

      let mdWithoutBlankLine = """
      | Col A | Col B |
      | --- | --- |
      | 1 | 2 |
      Prose paragraph with no pipe immediately following table.
      """
      guard let parsed2 = HaruTableBlock.fromMarkdown(mdWithoutBlankLine) else {
        preconditionFailure("Failed to parse table with trailing prose")
      }
      precondition(parsed2.rows.count == 1, "Table swallowed trailing prose without pipe: \(parsed2.rows.count)")
    }

    // Regression 2: Semantic table cell representation (never exposes raw Markdown while editing).
    do {
      let cell = HaruTableCell("[Project documentation](https://example.com)")
      precondition(cell.text == "Project documentation", "Table cell exposed raw Markdown: \(cell.text)")
      precondition(cell.runs.contains(where: { $0.kind == "url" && $0.value == "https://example.com" }), "Missing url run in table cell")
      let attr = HaruTableBlock.renderCellAttributed(
        cell, isHeader: false, alignment: .left, baseFont: HaruDocumentTypography.bodyFont())
      precondition(attr.string == "Project documentation", "Rendered cell exposed raw Markdown: \(attr.string)")
      let roundTripped = HaruTableBlock.cellFromAttributed(attr)
      precondition(roundTripped == cell, "Table cell semantic round-trip failed")
      precondition(roundTripped.markdown == "[Project documentation](https://example.com)", "Table cell Markdown export mismatch: \(roundTripped.markdown)")
    }

    // Regression 3: Standalone URL paste produces a semantic link run.
    do {
      let pasted = RichDocument.pasted("https://example.com/docs")
      precondition(pasted.body == "https://example.com/docs", "Unexpected URL body")
      precondition(
        pasted.runs.contains(where: { $0.kind == "url" && $0.value == "https://example.com/docs" }),
        "Standalone pasted URL was not converted into a semantic link run"
      )
    }

    // Regression 4: Cmd+V image paste validation (readablePasteboardTypes + validateUserInterfaceItem).
    do {
      let editor = makeTextKit2ListTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
      editor.isEditable = true
      editor.attach = { _, _ in }
      precondition(editor.readablePasteboardTypes.contains(.png), "readablePasteboardTypes missing .png")
      precondition(editor.readablePasteboardTypes.contains(.fileURL), "readablePasteboardTypes missing .fileURL")
      precondition(editor.readablePasteboardTypes.contains(Formatting.nativeFragmentType), "readablePasteboardTypes missing nativeFragmentType")
      let pngItem = NSPasteboardItem()
      pngItem.setData(Data([0x89, 0x50, 0x4E, 0x47]), forType: .png)
      let testBoard = NSPasteboard.withUniqueName()
      testBoard.clearContents()
      testBoard.writeObjects([pngItem])
      precondition(editor.canPasteFromPasteboard(testBoard), "Image-only clipboard must be pasteable")
      testBoard.releaseGlobally()
    }

    do {
      let text = String(repeating: "ㅎ and 🌱\n", count: 4_000)
      let snapshot = NSAttributedString(string: text, attributes: [RichRun.key("bold"): "1"])
      let board = NSPasteboard.withUniqueName()
      defer { board.releaseGlobally() }
      precondition(board.writeObjects([Formatting.clipboardItem(snapshot)]))
      let item = board.pasteboardItems!.first!
      let cached = Formatting.readNativeFragment(item)
      let decoded = Formatting.readNativeFragment(item)
      precondition(cached?.text == text && cached == decoded)
      precondition(item.data(forType: .rtf)?.isEmpty == false)
    }

    // Regression 5: Canonical clipboard fragment preserves embeds across documents & avoids offset corruption.
    do {
      // Minimal valid 1x1 PNG
      let pngData = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
        0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE, 0x00, 0x00, 0x00,
        0x0C, 0x49, 0x44, 0x41, 0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00,
        0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D, 0xB0, 0x00, 0x00, 0x00,
        0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82
      ])
      let embed = HaruEmbedAttachment(
        embedID: "img-1", mediaKey: "key-1", title: "pixel.png", subtitle: "69 B", kindRaw: "image")
      var reads = 0
      embed.loadData = { reads += 1; return pngData }
      let sourceAttr = NSMutableAttributedString(string: "Before\n")
      sourceAttr.append(NSAttributedString(attachment: embed))
      sourceAttr.append(NSAttributedString(string: "\nAfter"))
      let clip = Formatting.clipboardItem(sourceAttr)
      precondition(reads == 1)
      guard let frag = Formatting.readNativeFragment(clip) else {
        preconditionFailure("Native clipboard fragment missing")
      }
      precondition(frag.embeds.count == 1 && frag.embeds[0].offset == 7 && frag.embeds[0].data == pngData,
                   "Portable embed missing from native clipboard fragment")
      precondition(clip.data(forType: .rtfd) != nil, "RTFD representation missing for embedded image")
      let htmlStr = clip.data(forType: .html).flatMap { String(data: $0, encoding: .utf8) } ?? ""
      precondition(htmlStr.contains("data:image/png;base64,"), "HTML clipboard missing portable image data URI")
      let plainStr = clip.string(forType: .string) ?? ""
      precondition(!plainStr.contains("\u{fffc}"), "Plain text clipboard leaked U+FFFC")

      // Paste into a different editor where img-1 is unavailable in destination doc, exercising importEmbed.
      let dest = makeTextKit2ListTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
      dest.isEditable = true
      dest.loadRich("", runs: [], embeds: [])
      dest.makeAttachment = { id in
        let missing = HaruEmbedAttachment(embedID: id, title: "Attachment", subtitle: "Unavailable", kindRaw: "file")
        missing.isUnavailable = true
        return missing
      }
      var importedCount = 0
      dest.importEmbed = { copied in
        importedCount += 1
        return HaruEmbedAttachment(
          embedID: "imported-\(importedCount)", mediaKey: copied.mediaKey,
          title: copied.title, kindRaw: copied.kindRaw)
      }
      dest.pasteNativeFragment(frag)
      precondition(importedCount == 1, "Expected cross-document embed import")
      let pastedEmbed = dest.textStorage?.attribute(.attachment, at: 7, effectiveRange: nil) as? HaruEmbedAttachment
      precondition(pastedEmbed?.embedID == "imported-1", "Imported embed not placed at exact offset")
    }

    do {
      var table = HaruTableBlock.fromMarkdown("| A | B |\n| :--- | :--- |\n| 1 | 2 |")!
      table.widths = [1: 174]
      table.rows[0].cells[1] = HaruTableCell(text: "🌱", runs: [
        RichRun(kind: "highlight", start: 0, length: 2, value: "green")
      ])
      table.rows[0].cells[0] = HaruTableCell("**One**")
      let item = Formatting.clipboardItem(table.attributedPayload())
      precondition(table.toHTML().contains("<strong>One</strong>"))
      precondition(item.string(forType: .string) == "A\tB\nOne\t🌱")
      precondition(item.string(forType: Formatting.standardMarkdown)?.contains("**One**") == true)
      let fragment = Formatting.readNativeFragment(item)
      precondition(fragment?.richBlocks.blocks.first?.objects.first?.table == table,
        "Native clipboard lost table widths or local Unicode marks")
      let slice = table.selected(HaruTableCellRange(anchor: .init(row: 1, col: 1), focus: .init(row: 1, col: 1)))!
      precondition(slice.widths == [0: 174] && slice.toTSV() == "🌱")
      let pasted = HaruTableBlock.empty().pastingCells([slice.header.cells], atRow: 2, col: 2)
      precondition(pasted.cell(row: 2, col: 2) == table.rows[0].cells[1])
      let mixed = NSMutableAttributedString(string: "🌱", attributes: [RichRun.key("bold"): "1"])
      mixed.append(NSAttributedString(string: " \n"))
      mixed.append(table.attributedPayload())
      mixed.append(NSAttributedString(string: "\n"))
      mixed.append(NSAttributedString(attachment: HaruEmbedAttachment(
        embedID: "file-1", mediaKey: "key-1", title: "a.pdf", kindRaw: "file")))
      let clip = Formatting.clipboardItem(mixed)
      let native = Formatting.readNativeFragment(clip)!
      precondition(native.embeds.first?.offset == 6)
      precondition(native.attributed { _ in nil }.string == "🌱 \n\u{fffc}\na.pdf")
      let md = clip.string(forType: Formatting.standardMarkdown)!
      precondition(md.contains("**🌱**") && md.contains("[a.pdf](haru-file:key-1)"), md)
      precondition(clip.string(forType: .string) == "🌱 \nA\tB\nOne\t🌱\na.pdf")
      let payload = fragment?.runs.first { $0.kind == "payload" }?.value ?? ""
      precondition(HaruTableBlock.fromPayload(payload) == table)
    }

    // Regression 6: Caret and attachment selection semantics — caret adjacent to embed must not auto-snap.
    do {
      let editor = makeTextKit2ListTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
      editor.isEditable = true
      let embed = HaruEmbedAttachment(embedID: "e1", mediaKey: "k1", title: "pic.png", kindRaw: "image")
      editor.makeAttachment = { id in id == "e1" ? embed : nil }
      editor.loadRich("A\u{fffc}B", runs: [], embeds: [DocumentEmbed(offset: 1, id: "e1")])
      editor.setSelectedRange(NSRange(location: 0, length: 0))
      precondition(editor.selectedRange() == NSRange(location: 0, length: 0),
                   "Collapsed caret before embed on same line was snapped to object selection")
      editor.setSelectedRange(NSRange(location: 2, length: 0))
      precondition(editor.selectedRange() == NSRange(location: 2, length: 0),
                   "Collapsed caret after embed on same line was snapped to object selection")
    }

    // Regression 7: Atomic slash command on empty line establishes heading typingAttributes & single undo.
    do {
      let editor = makeTextKit2ListTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
      let win = NSWindow(contentRect: NSRect(x: -3000, y: 100, width: 400, height: 200),
                         styleMask: .borderless, backing: .buffered, defer: false)
      win.contentView = editor
      editor.isEditable = true
      editor.allowsUndo = true
      editor.loadRich("/heading", runs: [], embeds: [])
      let undo = editor.undoManager!
      undo.removeAllActions()
      undo.groupsByEvent = false
      undo.beginUndoGrouping()
      let h1 = WritingAction.block(alias: "h1", insertion: "# ")!
      editor.executeSlashStyle(h1, replacing: NSRange(location: 0, length: 8))
      undo.endUndoGrouping()
      // A blank heading stores its style on the paragraph terminator.
      let headingStorage = editor.textStorage!
      precondition(HaruBlockSentinel.logicalString(of: headingStorage) == "\n"
        && headingStorage.attribute(RichRun.key("heading"), at: 0, effectiveRange: nil) as? String == "1"
        && editor.selectedRange() == NSRange(location: 0, length: 0),
        "Slash trigger should become a single empty heading")
      precondition(editor.typingAttributes[RichRun.key("heading")] as? String == "1",
                   "Empty heading line lost heading typingAttributes")
      undo.undo()
      precondition(editor.string == "/heading", "Single undo did not restore slash trigger: \(editor.string)")
      win.orderOut(nil)
    }

    do {
      let editor = NativeTextSystem.makeEditor()
      editor.baseFont = HaruDocumentTypography.bodyFont()
      editor.isEditable = true
      final class PreviewWindow: NSWindow {
        var acceptsHover = false
        override var isKeyWindow: Bool { acceptsHover }
      }
      let win = PreviewWindow(contentRect: NSRect(x: -3000, y: 100, width: 500, height: 300),
        styleMask: .borderless, backing: .buffered, defer: false)
      win.contentView = editor
      editor.isRichText = true
      win.makeFirstResponder(editor)
      let exitBlock = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: 0, windowNumber: win.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
      let trigger = NSRange(location: 0, length: 2)
      for (command, source) in [("latex", #"\frac{1}{2}"#), ("mermaid", "flowchart LR\nA --> B")] {
        editor.loadRich("/x\nFollowing", runs: [], embeds: [])
        editor.editWritingObject(WritingObject.new(command)!, replacing: trigger)
        precondition(editor.selectedRange().location == 0)
        precondition(win.firstResponder === editor)
        precondition(RichDocument.isCode(editor.textStorage!, at: 0), editor.textStorage!.description)
        guard let caret = editor.caretSelectionRect(for: editor.selectedRange()),
          let prompt = editor.geometry.visualLine(at: 0) else { fatalError("Missing empty source geometry") }
        precondition(abs(prompt.insertionX(at: 0) - caret.minX) < 0.5)
        editor.insertText(source, replacementRange: NSRange(location: NSNotFound, length: 0))
        _ = editor.caretSelectionRect(for: NSRange(location: 0, length: 0))
        guard let typed = editor.geometry.visualLine(at: 0) else { fatalError("Missing source row") }
        precondition(abs(typed.baseline - prompt.baseline) < 0.5, "Source prompt moved on typing")
        precondition(RichDocument.isCode(editor.textStorage!, at: 0), editor.textStorage!.description)
        precondition(editor.performKeyEquivalent(with: exitBlock), "Exit failed for \(command)")
        precondition(WritingObject.read(editor.textStorage!, at: 0)?.0.source == source, "Source lost for \(command)")
        precondition(editor.string == "\u{fffc}\n\nFollowing")
        precondition(editor.selectedRange() == NSRange(location: 2, length: 0))
        precondition(!RichDocument.isCode(editor.textStorage!, at: editor.selectedRange().location))
        let (preview, range) = WritingObject.read(editor.textStorage!, at: 0)!
        let previewBox = editor.previewBlockCardRect(for: range, storage: editor.textStorage!, ensureLayout: true)!
        precondition(previewBox.height >= HaruBlockLayoutMetrics.standard.emptySourceMinHeight - 1)
        let hover = NSPoint(x: editor.bounds.midX, y: previewBox.midY)
        win.acceptsHover = false
        editor.updateCodeBlockHover(at: hover)
        func findAction(_ view: NSView) -> NSButton? {
          if let button = view as? NSButton, button.title == (preview.diagram ? "Edit Mermaid" : "Edit LaTeX") { return button }
          for child in view.subviews { if let result = findAction(child) { return result } }
          return nil
        }
        precondition(findAction(editor)?.isHiddenOrHasHiddenAncestor != false)
        win.acceptsHover = true
        editor.updateCodeBlockHover(at: hover)
        guard let button = findAction(editor), !button.isHiddenOrHasHiddenAncestor else { fatalError("Missing preview overlay \(editor.bounds) \(editor.subviews) \(editor.characterIndexForInsertion(at: NSPoint(x: editor.bounds.midX, y: previewBox.midY)))") }
        button.performClick(nil)
        let sourceCard = editor.codeBlockCardRect(for: NSRange(location: 0, length: source.utf16.count + 1), storage: editor.textStorage!, ensureLayout: true)!
        precondition(sourceCard.height >= HaruBlockLayoutMetrics.standard.emptySourceMinHeight - 1)
        precondition(editor.string == source + "\n\nFollowing", editor.string)
        precondition(editor.performKeyEquivalent(with: exitBlock))
        let repeated = editor.previewBlockCardRect(for: range, storage: editor.textStorage!, ensureLayout: true)!.height
        precondition(abs(repeated - previewBox.height) < 1, "Preview drift \(previewBox.height) -> \(repeated)")
        editor.editWritingObject(preview, replacing: range)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        precondition(editor.emptyBlock("fence", at: 0) == nil)
        precondition(editor.performKeyEquivalent(with: exitBlock))
        precondition(WritingObject.read(editor.textStorage!, at: 0)?.0.source == "\n" + source)
      }
      for style in [WritingAction.callout, WritingAction.block(alias: "blockquote", insertion: "> ")!] {
        editor.loadRich("/x\n/x", runs: [], embeds: [])
        editor.executeSlashStyle(.table, replacing: trigger)
        let table = editor.textStorage!.attribute(.attachment, at: 0, effectiveRange: nil) as? HaruTableAttachment
        precondition(table?.table.columnCount == 3 && table?.table.totalRowCount == 3, editor.string)
        precondition(editor.string == "\u{fffc}\n/x", editor.string)
        for command in ["row", "column"] {
          let (_, updated) = Formatting.insertion(command, label: nil, storage: editor.textStorage!, selection: NSRange(location: 0, length: 0))!
          let grid = HaruTablePayload.table(in: updated.attribute(RichRun.key("payload"), at: 0, effectiveRange: nil))!
          precondition(grid.columnCount == (command == "column" ? 4 : 3))
          precondition(grid.totalRowCount == (command == "row" ? 4 : 3))
        }
        editor.executeSlashStyle(style, replacing: NSRange(location: 2, length: 2))
        precondition(editor.emptyBlock("quote", at: 2) != nil)
        editor.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        precondition(editor.selectedRange().location == 2)
        precondition(editor.emptyBlock("quote", at: 2) == nil)
        precondition(editor.textStorage!.attribute(.attachment, at: 0, effectiveRange: nil) as? HaruTableAttachment === table)
        editor.loadRich("/x", runs: [], embeds: [])
        editor.executeSlashStyle(style, replacing: trigger)
        editor.insertText("First", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        precondition(editor.emptyBlock("quote", at: 6) == nil)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        precondition(editor.selectedRange().location == 6, editor.string.debugDescription)
        precondition(editor.typingAttributes[RichRun.key("quote")] == nil)
        editor.loadRich("/x", runs: [], embeds: [])
        editor.executeSlashStyle(style, replacing: trigger)
        editor.insertText("Quote", replacementRange: editor.selectedRange())
        precondition(editor.performKeyEquivalent(with: exitBlock))
        editor.insertText("Body", replacementRange: editor.selectedRange())
        precondition(editor.string == "Quote\nBody", editor.string.debugDescription)
        precondition(editor.textStorage!.attribute(RichRun.key("quote"), at: 6, effectiveRange: nil) == nil)
      }
      for (kind, value) in [("quote","1"), ("quote","NOTE"), ("fence","swift")] {
        for length in [4, 5] {
          editor.loadRich("Text\nFollowing", runs: [
            RichRun(kind: kind, start: 0, length: length, value: value),
            RichRun(kind: "heading", start: 5, length: 9, value: "2")
          ], embeds: [])
          editor.setSelectedRange(NSRange(location: 2, length: 0))
          precondition(editor.performKeyEquivalent(with: exitBlock))
          precondition(editor.string == "Text\n\nFollowing", editor.string)
          precondition(editor.selectedRange().location == 5)
          editor.insertText("Body", replacementRange: editor.selectedRange())
          precondition(editor.string == "Text\nBody\nFollowing", editor.string)
          precondition(editor.textStorage!.attribute(RichRun.key(kind), at: 5, effectiveRange: nil) == nil)
          precondition(editor.textStorage!.attribute(RichRun.key("heading"), at: 10, effectiveRange: nil) != nil)
        }
      }
      editor.loadRich("Before\n/xAfter", runs: [], embeds: [])
      editor.executeSlashStyle(.divider, replacing: NSRange(location: 7, length: 2))
      let withRule = editor.string
      let following = (withRule as NSString).range(of: "After").location
      editor.setSelectedRange(NSRange(location: following, length: 0))
      editor.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
      precondition(editor.selectedRange() == NSRange(location: 7, length: following - 8))
      precondition(editor.string == withRule)
      editor.doCommand(by: #selector(NSResponder.moveRight(_:)))
      precondition(editor.selectedRange().location == following)
      editor.deleteBackward(nil)
      editor.deleteBackward(nil)
      precondition(editor.string == "Before\nAfter", editor.string)
      editor.loadRich("/xAfter", runs: [], embeds: [])
      editor.executeSlashStyle(.divider, replacing: trigger)
      editor.setSelectedRange(NSRange(location: 0, length: 0))
      editor.deleteForward(nil)
      precondition(editor.selectedRange().length > 1)
      editor.deleteForward(nil)
      precondition(editor.string == "After")
      editor.loadRich("/x", runs: [], embeds: [])
      editor.executeSlashCommand("collapse", replacing: trigger)
      editor.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
      precondition(!editor.string.contains("▾"))
      win.orderOut(nil)
    }

    #if TASKS && HARU_BENCH
    do {
      let directory = FileManager.default.temporaryDirectory.appending(path: "haru-smoke.commands.\(UUID())")
      setenv("HARU_TEST_DIR", directory.path, 1)
      let library = TaskList()
      let picker = EditorSuggestions()
      picker.configure(library, id: UUID())
      picker.selection = { ("#", NSRange(location: 1, length: 0)) }
      picker.willEdit(NSRange(location: 0, length: 0), replacement: "#")
      picker.changed()
      precondition(picker.handle(.cancel), "Escape must cancel pending classification lookup")
      picker.willEdit(NSRange(location: 1, length: 0), replacement: " ")
      picker.changed()
      picker.willEdit(NSRange(location: 1, length: 1), replacement: "")
      picker.changed()
      precondition(!picker.handle(.cancel), "Stale # restarted lookup")
      var opened = ""
      picker.embedRequest = { kind, range in
        precondition(kind == .tasks && range.location == 0)
        opened = "task"
      }
      picker.extraCommands = [("labels", "Choose labels…", { opened = "labels" })]
      for (text, expected) in [("/task", "task"), ("/reference", "task"), ("/label", "labels")] {
        opened = ""
        picker.selection = { (text, NSRange(location: text.utf16.count, length: 0)) }
        picker.willEdit(NSRange(location: 0, length: 0), replacement: "/")
        picker.willEdit(NSRange(location: 1, length: 0), replacement: String(text.dropFirst()))
        picker.changed()
        precondition(picker.handle(.accept) && opened == expected, "Wrong command for \(text)")
      }
    }
    #endif

    do {
      precondition(EditorSuggestions.classification(for: .tasks) == .labels)
      precondition(EditorSuggestions.classification(for: .journal) == .tags)
      precondition(EditorSuggestions.classification(for: .notes) == .tags)
      let picker = EditorSuggestions()
      var body = ""
      var caret = 0
      var shown = 0
      picker.position = { shown += 1 }
      picker.selection = { (body, NSRange(location: caret, length: 0)) }
      func edit(_ value: String, deleting count: Int = 0) {
        let range = NSRange(location: caret - count, length: count)
        picker.willEdit(range, replacement: value)
        body = (body as NSString).replacingCharacters(in: range, with: value)
        caret = range.location + value.utf16.count
        picker.validate()
        picker.changed()
      }
      edit("/")
      precondition(shown == 1)
      edit(" ")
      edit("", deleting: 1)
      edit("h")
      precondition(shown == 1 && !picker.handle(.accept))
      edit("/", deleting: 2)
      edit("h")
      edit("", deleting: 1)
      precondition(shown == 4 && picker.handle(.cancel))
      edit("h")
      precondition(!picker.handle(.accept))
      edit("/")
      caret -= 1
      picker.validate()
      caret += 1
      edit("h")
      precondition(!picker.handle(.accept))
      edit(" https:")
      edit("/")
      edit("/")
      precondition(!picker.handle(.accept))
    }

    // Drive the native delegate order, including selection notifications
    // that AppKit may send between shouldChangeText and textDidChange.
    do {
      let view = NativeTextSystem.makeEditor()
      let window = NSWindow(contentRect: NSRect(x: -3000, y: 100, width: 500, height: 300),
        styleMask: .borderless, backing: .buffered, defer: false)
      window.contentView = view
      view.isEditable = true
      view.isRichText = true
      view.baseFont = HaruDocumentTypography.bodyFont()
      view.loadRich("", runs: [], embeds: [])
      let coordinator = WritingView.Coordinator(.constant(""))
      let picker = coordinator.suggestions
      view.delegate = coordinator
      window.makeFirstResponder(view)
      picker.storage = view.textStorage
      picker.selection = { [weak view] in view.map { ($0.string, $0.selectedRange()) } }
      view.selectionChanged = { picker.validate() }
      view.suggestionEdit = { picker.willEdit($0, replacement: $1) }
      var presentations = 0
      picker.position = { presentations += 1 }
      let insertion = NSRange(location: NSNotFound, length: 0)
      view.insertText("/", replacementRange: insertion)
      precondition(presentations == 1, "Native slash did not open")
      view.insertText(" ", replacementRange: insertion)
      view.deleteBackward(nil)
      precondition(view.string == "/" && presentations == 1 && !picker.handle(.accept))
      view.deleteBackward(nil)
      view.insertText("/", replacementRange: insertion)
      view.insertText("h", replacementRange: insertion)
      view.deleteBackward(nil)
      precondition(presentations == 4 && picker.handle(.cancel), "Live query lost during native edit")
      view.suggestionKey = { picker.handle($0) }
      picker.insertRich = { range, style, _ in view.executeSlashStyle(style!, replacing: range) }
      view.deleteBackward(nil)
      for ch in "hello /call" { view.insertText(String(ch), replacementRange: insertion) }
      view.doCommand(by: #selector(NSResponder.insertTab(_:)))
      precondition(view.string == "hello ", view.string)
      precondition(view.textStorage?.attribute(RichRun.key("quote"), at: 0, effectiveRange: nil) as? String == "NOTE")
      view.loadRich("hello ", runs: [], embeds: [])
      view.setSelectedRange(NSRange(location: 6, length: 0))
      for ch in "/call" { view.insertText(String(ch), replacementRange: insertion) }
      precondition(picker.handle(.cancel))
      view.doCommand(by: #selector(NSResponder.insertTab(_:)))
      view.insertText("\t", replacementRange: insertion)
      precondition(view.string == "hello /call" && view.selectedRange().location == 11)
      view.suggestionKey = { _ in preconditionFailure("Source Tab reached external completions") }
      for language in ["python", "mermaid-source", "latex-source"] {
        view.loadRich("before\nA\nB\nafter", runs: [], embeds: [])
        let source = NSRange(location: 7, length: 4)
        let fence = RichRun.key("fence")
        view.textStorage!.addAttribute(fence, value: language, range: source)
        view.setSelectedRange(NSRange(location: 7, length: 0))
        view.doCommand(by: #selector(NSResponder.insertTab(_:)))
        precondition(window.firstResponder === view && view.string == "before\n\tA\nB\nafter")
        precondition(view.textStorage!.attribute(fence, at: 7, effectiveRange: nil) as? String == language)
        view.insertBacktab(nil)
        precondition(view.string == "before\nA\nB\nafter")
        view.setSelectedRange(NSRange(location: 7, length: 6))
        view.insertTab(nil)
        precondition(view.string == "before\nA\nB\nafter")
        view.setSelectedRange(source)
        view.insertTab(nil)
        precondition(view.string == "before\n\tA\n\tB\nafter" && window.firstResponder === view)
      }
      window.orderOut(nil)
    }

    // Inline commands use UTF-16 trigger offsets and preserve text on both sides.
    do {
      let body = "🌱 Title /h2suffix"
      let trigger = (body as NSString).range(of: "/h2")
      let picker = EditorSuggestions()
      picker.selection = { (body, NSRange(location: NSMaxRange(trigger), length: 0)) }
      var applied = false
      picker.insertRich = { range, action, _ in
        precondition(range == trigger && action?.marker == "## ")
        let paragraph = NSAttributedString(string: body, attributes: [RichRun.key("heading"): "1"])
        let (patch, _) = Formatting.slashStyle(action!, in: paragraph, trigger: range,
          base: NSFont.systemFont(ofSize: 16))!
        precondition(patch.content.string == "🌱 Title suffix")
        precondition(patch.selection.location == trigger.location)
        precondition(patch.content.attribute(RichRun.key("heading"), at: 0, effectiveRange: nil) as? String == "2")
        applied = true
      }
      picker.willEdit(NSRange(location: trigger.location, length: 0), replacement: "/")
      picker.willEdit(NSRange(location: trigger.location + 1, length: 0), replacement: "h2")
      picker.changed()
      precondition(picker.handle(.accept) && applied)
      for command in ["latex", "mermaid", "date"] {
        let object = WritingObject.new(command)!
        let part = object.replacement(source: object.source, day: object.day)
        let (restored, range) = WritingObject.read(part, at: 0)!
        precondition(range.length == part.length && restored.source == object.source)
        precondition(restored.kind == object.kind)
      }
      let callout = Formatting.styled(NSAttributedString(string: "Text"),
        selection: NSRange(location: 0, length: 4), action: WritingAction.callout)!.1
      precondition(callout.attribute(RichRun.key("quote"), at: 0, effectiveRange: nil) as? String == "NOTE")
    }

    do {
      let editor = NativeTextSystem.makeEditor()
      editor.baseFont = HaruDocumentTypography.bodyFont()
      editor.isEditable = true
      editor.loadRich("🌱", runs: [], embeds: [])
      editor.setSelectedRange(NSRange(location: 2, length: 0))
      editor.doCommand(by: NSSelectorFromString("insertTab:"))
      precondition(editor.string == "🌱" && editor.selectedRange().location == 2)
      editor.setSelectedRange(NSRange(location: 0, length: 2))
      editor.insertTab(nil)
      precondition(editor.string == "🌱" && editor.selectedRange().length == 2)
      editor.loadRich("  9. item", runs: [], embeds: [])
      editor.setSelectedRange(NSRange(location: 9, length: 0))
      editor.doCommand(by: NSSelectorFromString("insertNewline:"))
      precondition(editor.string == "  9. item\n  10. ")
      editor.doCommand(by: NSSelectorFromString("insertNewline:"))
      precondition(HaruBlockSentinel.logicalString(of: editor.textStorage!) == "  9. item\n")
      editor.doCommand(by: NSSelectorFromString("insertNewline:"))
      let caret = editor.caretSelectionRect(for: editor.selectedRange())
      precondition(HaruBlockSentinel.logicalString(of: editor.textStorage!).hasSuffix("\n\n") && (caret?.height ?? 0) > 0)
      editor.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
      for marker in ["☐", "☑"] {
        editor.loadRich(marker + " \nFollowing", runs: [], embeds: [])
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        func markerCenter() -> CGFloat {
          _ = editor.caretSelectionRect(for: editor.selectedRange())
          guard let font = editor.baseFont, let row = editor.geometry.visualLine(at: 1),
            let icon = editor.linkIconRect(at: 0, kern: ceil(font.pointSize) + 1, font: font)
          else { fatalError("Missing checklist geometry") }
          precondition(abs(icon.midY - row.capCenter) < 0.5)
          return icon.midY
        }
        let emptyCenter = markerCenter()
        editor.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(abs(markerCenter() - emptyCenter) < 0.5, "Checkbox moved on typing")
      }
      editor.loadRich("☐ item\n☑ item", runs: [], embeds: [])
      editor.setSelectedRange(NSRange(location: 0, length: editor.textStorage!.length))
      editor.applyStyle(WritingAction.inline[0])
      for offset in [0, 7] {
        let storage = editor.textStorage!
        precondition(storage.attribute(Formatting.checkMarker, at: offset, effectiveRange: nil) != nil)
        precondition(storage.attribute(Formatting.linkIcon, at: offset, effectiveRange: nil) != nil)
      }
    }

    // Tab leaves the editor only at an unambiguous document edge and follows
    // the native key-view loop in both directions.
    do {
      final class FocusTarget: NSView {
        override var acceptsFirstResponder: Bool { true }
      }
      let window = NSWindow(contentRect: NSRect(x: -3000, y: 100, width: 500, height: 220),
        styleMask: .borderless, backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      let root = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 220))
      let before = FocusTarget(frame: NSRect(x: 10, y: 10, width: 100, height: 24))
      let editor = NativeTextSystem.makeEditor()
      editor.frame = NSRect(x: 10, y: 50, width: 480, height: 120)
      let after = FocusTarget(frame: NSRect(x: 10, y: 180, width: 100, height: 24))
      editor.isEditable = true
      editor.isRichText = true
      editor.richEditing = true
      editor.loadRich("body", runs: [], embeds: [])
      root.addSubview(before)
      root.addSubview(editor)
      root.addSubview(after)
      window.contentView = root
      before.nextKeyView = editor
      editor.nextKeyView = after
      after.nextKeyView = before

      precondition(window.makeFirstResponder(editor))
      editor.setSelectedRange(NSRange(location: 4, length: 0))
      editor.insertTab(nil)
      precondition(window.firstResponder === after, "Tab at document end did not follow the native key-view loop")

      precondition(window.makeFirstResponder(editor))
      editor.setSelectedRange(NSRange(location: 0, length: 0))
      editor.insertBacktab(nil)
      precondition(window.firstResponder === before, "Shift-Tab at document start did not follow the native key-view loop")

      precondition(window.makeFirstResponder(editor))
      editor.setSelectedRange(NSRange(location: 2, length: 0))
      editor.insertTab(nil)
      precondition(window.firstResponder === editor && editor.selectedRange().location == 2,
        "Tab in the middle of text must remain in the editor")
      editor.setSelectedRange(NSRange(location: 0, length: 1))
      editor.insertBacktab(nil)
      precondition(window.firstResponder === editor && editor.selectedRange().length == 1,
        "Shift-Tab with a selection must remain in the editor")
      window.orderOut(nil)
    }

    // Appearance refreshes may update visual attributes and inline previews,
    // while the document, selection and undo history remain unchanged.
    do {
      let window = NSWindow(contentRect: NSRect(x: -3000, y: 100, width: 420, height: 220),
        styleMask: .borderless, backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      let editor = NativeTextSystem.makeEditor()
      editor.frame = NSRect(x: 0, y: 0, width: 420, height: 220)
      editor.isEditable = true
      editor.isRichText = true
      editor.richEditing = true
      editor.allowsUndo = true
      editor.baseFont = HaruDocumentTypography.bodyFont()
      window.contentView = editor
      editor.loadRich("Bold", runs: [RichRun(kind: "bold", start: 0, length: 4, value: "")], embeds: [])
      editor.refreshFormatting()
      editor.setSelectedRange(NSRange(location: 2, length: 0))
      let beforeText = editor.string
      let beforeRunSummary = RichDocument.runs(in: editor.textStorage!).map {
        "\($0.kind):\($0.start):\($0.length):\($0.value)"
      }
      let beforeRevision = editor.documentRevision
      let beforeUndoDepth = editor.editorHistory.undoDepth
      let beforeSelection = editor.selectedRange()
      editor.appearance = NSAppearance(named: .darkAqua)
      editor.viewDidChangeEffectiveAppearance()
      precondition(editor.string == beforeText, "Appearance refresh changed document text")
      let afterRunSummary = RichDocument.runs(in: editor.textStorage!).map {
        "\($0.kind):\($0.start):\($0.length):\($0.value)"
      }
      precondition(afterRunSummary == beforeRunSummary, "Appearance refresh changed semantic formatting")
      precondition(editor.documentRevision == beforeRevision, "Appearance refresh advanced the document revision")
      precondition(editor.editorHistory.undoDepth == beforeUndoDepth, "Appearance refresh added an undo event")
      precondition(editor.selectedRange() == beforeSelection, "Appearance refresh changed the selection")
      window.orderOut(nil)
    }

    // Regression 8: In-place inline attribute mutation preserves selection and supports undo.
    do {
      let editor = makeTextKit2ListTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
      let win = NSWindow(contentRect: NSRect(x: -3000, y: 100, width: 400, height: 200),
                         styleMask: .borderless, backing: .buffered, defer: false)
      win.contentView = editor
      editor.isEditable = true
      editor.allowsUndo = true
      editor.loadRich("Hello world", runs: [], embeds: [])
      editor.setSelectedRange(NSRange(location: 0, length: 5))
      let undo = editor.undoManager!
      undo.removeAllActions()
      undo.groupsByEvent = false
      undo.beginUndoGrouping()
      let bold = WritingAction.inline.first(where: { $0.marker == "**" })!
      precondition(editor.applyInlineAttributes(bold, in: NSRange(location: 0, length: 5)), "Expected in-place bold")
      undo.endUndoGrouping()
      precondition(editor.selectedRange() == NSRange(location: 0, length: 5), "Selection changed on in-place bold")
      precondition(RichDocument.runs(in: editor.textStorage!).contains(where: { $0.kind == "bold" && $0.start == 0 && $0.length == 5 }))
      undo.undo()
      precondition(RichDocument.runs(in: editor.textStorage!).isEmpty, "Undo did not revert in-place bold")
      win.orderOut(nil)
    }

    // Regression 9: Media identity & image cache stability across 100 typed characters above and below.
    do {
      let pngData = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
        0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE, 0x00, 0x00, 0x00,
        0x0C, 0x49, 0x44, 0x41, 0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00,
        0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D, 0xB0, 0x00, 0x00, 0x00,
        0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82
      ])
      HaruMediaPresentationCache.shared.removeAll()
      let editor = makeTextKit2ListTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
      editor.isEditable = true
      var makeCount = 0
      let desc = HaruEmbedDescriptor(
        embedID: "stable-img", mediaKey: "stable-key", title: "stable.png", transcript: nil, displayFraction: 1)
      editor.describeAttachment = { id in id == "stable-img" ? desc : nil }
      editor.makeAttachment = { id in
        guard id == "stable-img" else { return nil }
        makeCount += 1
        let e = HaruEmbedAttachment(
          embedID: id, mediaKey: "stable-key", title: "stable.png", subtitle: "69 B", kindRaw: "image")
        e.cacheScope = "test-scope"
        e.loadData = { pngData }
        return e
      }
      editor.loadRich("Top\n\u{fffc}\nBottom", runs: [], embeds: [DocumentEmbed(offset: 4, id: "stable-img")])
      guard let originalEmbed = editor.textStorage?.attribute(.attachment, at: 4, effectiveRange: nil) as? HaruEmbedAttachment else {
        preconditionFailure("Original image attachment missing")
      }
      // Prime the shared media presentation cache once.
      let semaphore = DispatchSemaphore(value: 0)
      var decoded: CGImage?
      Task { @MainActor in
        decoded = await HaruMediaPresentationCache.shared.loadImage(key: originalEmbed.imageCacheKey) { pngData }
        semaphore.signal()
      }
      while semaphore.wait(timeout: .now() + .milliseconds(10)) == .timedOut {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
      }
      precondition(decoded != nil, "Initial image decode failed")

      let baseline = HaruEditorStats.shared.snapshot().counters
      let initialMakeCount = makeCount

      // Type 100 characters above and 100 characters below the image, echoing each edit through loadRich.
      for i in 0..<100 {
        let ch = i % 2 == 0 ? "a" : "한"
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.insertText(ch, replacementRange: editor.selectedRange())
        let body = editor.string
        let runs = editor.currentSemanticRuns()
        let embeds = editor.currentEmbeds().map { DocumentEmbed(offset: $0.0, id: $0.1) }
        editor.notePublishedDocument(body: body, runs: runs)
        editor.loadRich(body, runs: runs, embeds: embeds)

        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.insertText(ch, replacementRange: editor.selectedRange())
        let body2 = editor.string
        let runs2 = editor.currentSemanticRuns()
        let embeds2 = editor.currentEmbeds().map { DocumentEmbed(offset: $0.0, id: $0.1) }
        editor.notePublishedDocument(body: body2, runs: runs2)
        editor.loadRich(body2, runs: runs2, embeds: embeds2)
      }

      // Verify cached image is immediately available on a freshly instantiated InlineAttachmentCard
      // without triggering any additional file reads or decodes.
      precondition(HaruMediaPresentationCache.shared.cachedImage(for: originalEmbed.imageCacheKey) != nil,
                   "Cached image evicted or missing after typing")
      let after = HaruEditorStats.shared.snapshot().counters
      let additionalReads = (after["media.fileReads"] ?? 0) - (baseline["media.fileReads"] ?? 0)
      let additionalDecodes = (after["media.imageDecodes"] ?? 0) - (baseline["media.imageDecodes"] ?? 0)
      let replacedAttachments = (after["attachment.replaced"] ?? 0) - (baseline["attachment.replaced"] ?? 0)
      let placeholders = (after["media.placeholderShown"] ?? 0) - (baseline["media.placeholderShown"] ?? 0)

      precondition(additionalReads == 0, "Expected 0 additional image file reads, got \(additionalReads)")
      precondition(additionalDecodes == 0, "Expected 0 additional image decodes, got \(additionalDecodes)")
      precondition(replacedAttachments == 0, "Expected 0 unrelated attachment replacements, got \(replacedAttachments)")
      precondition(placeholders == 0, "Expected 0 loading placeholder reappearances, got \(placeholders)")
      precondition(makeCount == initialMakeCount, "Attachment was needlessly reconstructed \(makeCount - initialMakeCount) times")

      let finalOffset = editor.currentEmbeds().first?.0 ?? -1
      let finalEmbed = finalOffset >= 0
        ? editor.textStorage?.attribute(.attachment, at: finalOffset, effectiveRange: nil) as? HaruEmbedAttachment
        : nil
      precondition(finalEmbed === originalEmbed, "Original HaruEmbedAttachment instance identity was not preserved")
      let revision = editor.layoutRevision
      originalEmbed.displayFraction = 0.5
      originalEmbed.onReflow?()
      precondition(editor.layoutRevision > revision, "Resizing moved media did not invalidate fitted height")
    }

    // A prepared selection becomes stale if visual attributes change without a character edit.
    do {
      let editor = NativeTextSystem.makeEditor()
      editor.isEditable = true
      editor.isRichText = true
      editor.baseFont = HaruDocumentTypography.bodyFont()
      let body = String(repeating: "한글 🌱 editor text\n", count: 2400)
      editor.loadRich(body, runs: [], embeds: [])
      editor.refreshFormatting()
      editor.selectAll(nil)
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
      editor.applyStyle(WritingAction.inline[0])
      let styled = editor.currentSemanticRuns()
      // Paragraph separators are structural and remain unmarked.
      let bold = styled.filter { $0.kind == "bold" }
      let row = "한글 🌱 editor text\n".utf16.count
      precondition(bold.count == 2400 && bold.enumerated().allSatisfy { index, mark in
        mark.start == index * row && mark.length == row - 1
      })
      #if HARU_BENCH
      defer { editor.editorBoard.releaseGlobally() }
      editor.cut(nil)
      precondition(editor.string.isEmpty)
      editor.paste(nil)
      precondition(HaruBlockSentinel.logicalString(of: editor.textStorage!) == body && editor.currentSemanticRuns() == styled)
      let partial = NSRange(location: 3, length: body.utf16.count - 10)
      let expected = (body as NSString).substring(with: partial)
      editor.setSelectedRange(partial)
      editor.copy(nil)
      editor.setSelectedRange(NSRange(location: 0, length: 0))
      guard let item = editor.editorBoard.pasteboardItems?.first,
        let fragment = Formatting.readNativeFragment(item) else {
        preconditionFailure("Large partial copy lost its native representation")
      }
      precondition(fragment.text == expected && fragment.runs.contains { $0.kind == "bold" })
      precondition(item.data(forType: .html) != nil && item.string(forType: .string) != nil)
      #endif
    }

    // Wrap affinity and the native extra fragment are layout properties.
    // Exercise raw storage here so the rich trailing sentinel cannot mask EOF.
    do {
      let editor = NativeTextSystem.makeEditor()
      editor.frame = NSRect(x: 0, y: 0, width: 150, height: 400)
      editor.syncTypography(base: HaruDocumentTypography.bodyFont())
      editor.string = "A paragraph long enough to wrap across multiple lines.\n"
      let end = editor.textStorage!.length
      _ = editor.caretSelectionRect(for: NSRange(location: end, length: 0))
      guard let first = editor.geometry.visualLine(at: 0),
        let extra = editor.geometry.visualLine(at: end) else { fatalError("Missing TextKit rows") }
      let boundary = NSMaxRange(first.range)
      precondition(boundary < end && extra.range == NSRange(location: end, length: 0))
      precondition(editor.geometry.visualLine(at: boundary, affinity: .upstream)?.range == first.range)
      precondition(editor.geometry.visualLine(at: boundary)?.range.location == boundary)
    }

    // A formatted replacement owns one layout revision. The fitted host
    // can then use layoutChange to measure just the affected paragraphs.
    do {
      let editor = NativeTextSystem.makeEditor()
      editor.syncTypography(base: HaruDocumentTypography.bodyFont())
      editor.loadRich("one\ntwo", runs: [], embeds: [])
      let revision = editor.layoutRevision, serial = editor.layoutEditSerial
      editor.replaceRich(NSRange(location: 1, length: 1), with: NSAttributedString(string: "XYZ"))
      precondition(editor.layoutRevision == revision + 1)
      // TextKit can widen the edited range to include neighboring attributes.
      let change = editor.layoutChange(since: serial)
      precondition(change.map { $0.new.location <= 1 && NSMaxRange($0.new) >= 4 &&
        $0.new.length - $0.old.length == 2 } == true,
        "Expected one measured replacement, got \(String(describing: change)) at \(serial) -> \(editor.layoutEditSerial)")
    }

    do {
      let editor = NativeTextSystem.makeEditor()
      editor.syncTypography(base: HaruDocumentTypography.bodyFont())
      editor.loadRich("one\ntwo", runs: [], embeds: [])
      let revision = editor.layoutRevision
      editor.replaceRich(NSRange(location: 7, length: 0), with: NSAttributedString(string: "\n"))
      precondition(HaruBlockSentinel.hasSentinel(in: editor.textStorage!))
      precondition(editor.layoutRevision == revision + 1, "The same edit invalidated the final row twice")
    }

    // One fitted measurement can cover a formatted selection and a paste
    // beyond an untouched suffix, including a supplementary character.
    do {
      let editor = NativeTextSystem.makeEditor()
      editor.syncTypography(base: HaruDocumentTypography.bodyFont())
      editor.loadRich("hello한🌱", runs: [], embeds: [])
      let serial = editor.layoutEditSerial
      editor.setSelectedRange(NSRange(location: 0, length: 5))
      editor.applyStyle(WritingAction.inline[0])
      editor.replaceRich(NSRange(location: 8, length: 0), with: NSAttributedString(string: "hello"))
      let change = editor.layoutChange(since: serial)
      precondition(change?.old == NSRange(location: 0, length: 8))
      precondition(change?.new == NSRange(location: 0, length: 13))
    }

    // Local text geometry survives a scrolled host, nonzero inset and wrapping.
    do {
      let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 180, height: 90))
      let window = NSWindow(contentRect: scroll.frame, styleMask: .borderless, backing: .buffered, defer: false)
      window.contentView = scroll
      let editor = NativeTextSystem.makeEditor()
      editor.frame = NSRect(x: 0, y: 0, width: 180, height: 400)
      editor.textContainerInset = NSSize(width: 14, height: 12)
      scroll.documentView = editor
      editor.syncTypography(base: HaruDocumentTypography.bodyFont())
      editor.string = "First paragraph.\nA paragraph long enough to wrap across multiple visual rows."
      let offset = (editor.string as NSString).range(of: "paragraph long").location
      scroll.layoutSubtreeIfNeeded()
      scroll.contentView.scroll(to: NSPoint(x: 0, y: 10))
      scroll.reflectScrolledClipView(scroll.contentView)
      scroll.layoutSubtreeIfNeeded()
      let geometry = editor.geometry
      editor.textLayoutManager?.ensureLayout(for: geometry.coordinates.containerRect(editor.visibleRect))
      guard let anchor = geometry.popoverAnchor(for: NSRange(location: offset, length: 1)),
        let row = geometry.visualLine(at: offset),
        let caret = geometry.caretSelectionRect(for: NSRange(location: offset, length: 0))
      else { fatalError("Missing local insertion geometry") }
      let converted = geometry.coordinates.convert(anchor, to: scroll)
      let local = editor.convert(converted, from: scroll)
      precondition(abs(local.minX - anchor.minX) < 0.01 && abs(local.minY - anchor.minY) < 0.01)
      let hit = geometry.insertionOffset(at: NSPoint(x: caret.minX, y: caret.midY))
      precondition(hit == offset, "Expected \(offset), got \(String(describing: hit)) for caret \(caret), row \(row.bounds), anchor \(anchor)")
      precondition(geometry.paragraphStart(atY: row.bounds.midY) == ("First paragraph.\n" as NSString).length)
      precondition(row.ascent > 0 && row.descent >= 0 && anchor.intersects(row.bounds))
      precondition(geometry.popoverAnchor(for: NSRange(location: NSNotFound, length: 1)) == nil)
    }

    // P0: Production-editor caret geometry, typography synchronization, block escape,
    // boundary navigation, and caret-jump instrumentation.
    do {
      let win = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
      )
      let editor = NativeTextSystem.makeEditor()
      editor.frame = NSRect(x: 0, y: 0, width: 640, height: 420)
      editor.isEditable = true
      editor.isRichText = true
      editor.richEditing = true
      editor.textContainer?.widthTracksTextView = true
      editor.textContainer?.lineFragmentPadding = 0
      win.contentView = editor
      let base1x = HaruDocumentTypography.bodyFont(scale: 1.0)
      editor.syncTypography(base: base1x)

      // 1. Body paragraph style uses one lineHeightMultiple without stacked
      //    minimumLineHeight or lineSpacing (which TextKit 2 includes only for
      //    empty lines, making populated and empty carets disagree in height).
      let bodyStyle = HaruDocumentTypography.defaultBodyStyle(base: base1x)
      precondition(bodyStyle.minimumLineHeight == 0, "Expected minimumLineHeight == 0, got \(bodyStyle.minimumLineHeight)")
      precondition(
        bodyStyle.lineHeightMultiple == HaruDocumentTypography.continuousLineHeightMultiple,
        "Expected lineHeightMultiple == \(HaruDocumentTypography.continuousLineHeightMultiple), got \(bodyStyle.lineHeightMultiple)")
      precondition(bodyStyle.lineSpacing == 0, "Expected lineSpacing == 0, got \(bodyStyle.lineSpacing)")
      precondition(editor.font == base1x && editor.defaultParagraphStyle == bodyStyle)

      // 2. Typography synchronization across scale changes + caret geometry proportional to font metrics.
      editor.loadRich("Hello world\n\nHeading", runs: [
        RichRun(kind: "heading", start: 13, length: 7, value: "1")
      ], embeds: [])
      editor.refreshFormatting()
      editor.setSelectedRange(NSRange(location: 5, length: 0))
      let bodyMetrics1x = editor.captureCaretMetrics()
      if let rect = bodyMetrics1x.caretSelectionRect {
        precondition(
          rect.height <= bodyMetrics1x.fontMetricsHeight + 3.5,
          "Body caret height \(rect.height) inflated relative to font metrics \(bodyMetrics1x.fontMetricsHeight)"
        )
      }
      // Empty paragraph inherits clean body metrics.
      editor.setSelectedRange(NSRange(location: 12, length: 0))
      let emptyMetrics = editor.captureCaretMetrics()
      precondition(abs(emptyMetrics.effectiveFont.pointSize - base1x.pointSize) < 0.1)
      if let rect = emptyMetrics.caretSelectionRect {
        precondition(rect.height <= emptyMetrics.fontMetricsHeight + 3.5)
      }
      if let bodyRect = bodyMetrics1x.caretSelectionRect,
        let emptyRect = emptyMetrics.caretSelectionRect
      {
        precondition(
          abs(bodyRect.height - emptyRect.height) < 1.5,
          "Populated and empty body carets disagree: body=\(bodyRect.height) empty=\(emptyRect.height)")
      }
      // Scale up to 1.25x and verify native view defaults + layout synchronize.
      let base125x = HaruDocumentTypography.bodyFont(scale: 1.25)
      editor.syncTypography(base: base125x)
      editor.refreshFormatting()
      precondition(editor.font == base125x, "view.font not synchronized on scale change")
      precondition(
        editor.defaultParagraphStyle == HaruDocumentTypography.defaultBodyStyle(base: base125x),
        "view.defaultParagraphStyle not synchronized on scale change"
      )
      editor.setSelectedRange(NSRange(location: 5, length: 0))
      let bodyMetrics125x = editor.captureCaretMetrics()
      precondition(abs(bodyMetrics125x.effectiveFont.pointSize - base125x.pointSize) < 0.1)
      // Korean IME composition keeps body typography clean.
      editor.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
      precondition(editor.hasMarkedText())
      editor.insertText("한", replacementRange: NSRange(location: NSNotFound, length: 0))
      precondition(!editor.hasMarkedText())
      precondition(editor.typingAttributes[RichRun.key("fence")] == nil)
      editor.syncTypography(base: base1x)

      // 3. Triple-Return exit from code block at EOF (with auto-indent and deliberate whitespace).
      var jumpEvents: [ListTextView.CaretJumpEvent] = []
      editor.caretJumpObserver = { jumpEvents.append($0) }

      editor.loadRich("fn main() {\n    println!(\"hi\");", runs: [
        RichRun(kind: "fence", start: 0, length: 31, value: "rust")
      ], embeds: [])
      editor.refreshFormatting()
      editor.setSelectedRange(NSRange(location: 31, length: 0))
      // 1st Return: stays inside, creates auto-indented empty line.
      editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
      precondition(HaruBlockSentinel.logicalString(of: editor.textStorage!) == "fn main() {\n    println!(\"hi\");\n    ")
      precondition(editor.typingAttributes[RichRun.key("fence")] as? String == "rust")
      // 2nd Return: stays inside (2 trailing blank lines).
      editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
      precondition(HaruBlockSentinel.logicalString(of: editor.textStorage!) == "fn main() {\n    println!(\"hi\");\n\n    ")
      precondition(editor.typingAttributes[RichRun.key("fence")] as? String == "rust")
      // 3rd Return: strips the two trailing blank lines and exits cleanly to prose.
      editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
      precondition(
        HaruBlockSentinel.logicalString(of: editor.textStorage!) == "fn main() {\n    println!(\"hi\");\n",
        "Expected clean triple-Return code block exit, got \(HaruBlockSentinel.logicalString(of: editor.textStorage!).debugDescription)"
      )
      precondition(editor.typingAttributes[RichRun.key("fence")] == nil, "Fence leaked after triple-Return exit")
      editor.insertText("After", replacementRange: NSRange(location: NSNotFound, length: 0))
      let afterIdx = (HaruBlockSentinel.logicalString(of: editor.textStorage!) as NSString).range(of: "After").location
      precondition(editor.textStorage!.attribute(RichRun.key("fence"), at: afterIdx, effectiveRange: nil) == nil)
      precondition(
        !jumpEvents.contains { $0.kind == .logicalSelection || $0.kind == .layout },
        "Unexpected caret jumps during code escape: \(jumpEvents)"
      )

      // 3b. Deliberate user-typed whitespace is NOT discarded as blank on Return.
      editor.loadRich("let v = 1", runs: [
        RichRun(kind: "fence", start: 0, length: 9, value: "swift")
      ], embeds: [])
      editor.refreshFormatting()
      editor.setSelectedRange(NSRange(location: 9, length: 0))
      editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
      editor.insertText("  ", replacementRange: NSRange(location: NSNotFound, length: 0))
      editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
      editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
      // Only 1 trailing blank line exists after the deliberate "  " line, so still inside code.
      precondition(editor.typingAttributes[RichRun.key("fence")] as? String == "swift",
        "Deliberate user whitespace must not trigger premature exit")

      // 4. Meaningful blank lines in the MIDDLE of a code block are preserved on Return.
      editor.loadRich("line1\n\nline3", runs: [
        RichRun(kind: "fence", start: 0, length: 12, value: "swift")
      ], embeds: [])
      editor.refreshFormatting()
      editor.setSelectedRange(NSRange(location: 6, length: 0))
      editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
      precondition(HaruBlockSentinel.logicalString(of: editor.textStorage!) == "line1\n\n\nline3")
      precondition(editor.textStorage!.attribute(RichRun.key("fence"), at: 6, effectiveRange: nil) as? String == "swift")
      precondition(editor.textStorage!.attribute(RichRun.key("fence"), at: 7, effectiveRange: nil) as? String == "swift")

      // 5. Shift-Return (insertLineBreak) explicitly retains a newline inside the block even after 2 trailing breaks.
      editor.loadRich("let x = 1\n\n", runs: [
        RichRun(kind: "fence", start: 0, length: 11, value: "swift")
      ], embeds: [])
      editor.refreshFormatting()
      editor.setSelectedRange(NSRange(location: 11, length: 0))
      editor.doCommand(by: #selector(NSResponder.insertLineBreak(_:)))
      precondition(HaruBlockSentinel.logicalString(of: editor.textStorage!) == "let x = 1\n\n\n")
      precondition(editor.typingAttributes[RichRun.key("fence")] as? String == "swift")

      // 6. Triple-Return on empty final lines of mid-document code block creates a plain body line before following prose.
      editor.loadRich("let a = 1\n\n\nFollowing", runs: [
        RichRun(kind: "fence", start: 0, length: 12, value: "swift")
      ], embeds: [])
      editor.refreshFormatting()
      editor.setSelectedRange(NSRange(location: 11, length: 0))
      editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
      precondition(HaruBlockSentinel.logicalString(of: editor.textStorage!) == "let a = 1\n\nFollowing")
      precondition(editor.selectedRange() == NSRange(location: 10, length: 0))
      precondition(editor.typingAttributes[RichRun.key("fence")] == nil)
      editor.insertText("Prose", replacementRange: NSRange(location: NSNotFound, length: 0))
      precondition(HaruBlockSentinel.logicalString(of: editor.textStorage!) == "let a = 1\nProse\nFollowing")
      precondition(editor.textStorage!.attribute(RichRun.key("fence"), at: 10, effectiveRange: nil) == nil)

      // 7. Triple-Return on Mermaid/LaTeX source exits and renders preview (1st & 2nd stay inside).
      for (lang, src) in [("mermaid-source", "graph LR\nA --> B"), ("latex-source", #"E = mc^2"#)] {
        editor.loadRich(src, runs: [
          RichRun(kind: "fence", start: 0, length: src.utf16.count, value: lang)
        ], embeds: [])
        editor.refreshFormatting()
        editor.setSelectedRange(NSRange(location: src.utf16.count, length: 0))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        precondition(WritingObject.read(editor.textStorage!, at: 0) == nil, "1st Return must stay in \(lang)")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        precondition(WritingObject.read(editor.textStorage!, at: 0) == nil, "2nd Return must stay in \(lang)")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let restored = WritingObject.read(editor.textStorage!, at: 0)
        precondition(restored?.0.source == src, "Expected preview with trimmed source for \(lang), got \(String(describing: restored?.0.source))")
        precondition(editor.typingAttributes[RichRun.key("fence")] == nil)
      }

      // 8. Arrow-key boundary navigation: Down arrow from final line exits EOF block; Up arrow from line 0 inserts prose above.
      editor.loadRich("let z = 0", runs: [
        RichRun(kind: "fence", start: 0, length: 9, value: "swift")
      ], embeds: [])
      editor.refreshFormatting()
      editor.setSelectedRange(NSRange(location: 9, length: 0))
      editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
      precondition(HaruBlockSentinel.logicalString(of: editor.textStorage!) == "let z = 0\n")
      precondition(editor.selectedRange() == NSRange(location: 10, length: 0))
      precondition(editor.typingAttributes[RichRun.key("fence")] == nil)

      editor.loadRich("let z = 0", runs: [
        RichRun(kind: "fence", start: 0, length: 9, value: "swift")
      ], embeds: [])
      editor.refreshFormatting()
      editor.setSelectedRange(NSRange(location: 0, length: 0))
      editor.doCommand(by: #selector(NSResponder.moveUp(_:)))
      precondition(HaruBlockSentinel.logicalString(of: editor.textStorage!) == "\nlet z = 0")
      precondition(editor.selectedRange() == NSRange(location: 0, length: 0))
      precondition(editor.typingAttributes[RichRun.key("fence")] == nil)

      // 9. Clicking below a trailing code block card exits into ordinary body prose.
      editor.loadRich("let bottom = 1", runs: [
        RichRun(kind: "fence", start: 0, length: 14, value: "swift")
      ], embeds: [])
      editor.refreshFormatting()
      editor.setSelectedRange(NSRange(location: 5, length: 0))
      let cardBox = editor.blockBounds(for: NSRange(location: 0, length: 14))!
      let clickPointInView = NSPoint(x: 40, y: cardBox.maxY + 24)
      let clickPointInWin = editor.convert(clickPointInView, to: nil)
      let mouseEvent = NSEvent.mouseEvent(
        with: .leftMouseDown,
        location: clickPointInWin,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: win.windowNumber,
        context: nil,
        eventNumber: 1,
        clickCount: 1,
        pressure: 1
      )!
      editor.mouseDown(with: mouseEvent)
      precondition(HaruBlockSentinel.logicalString(of: editor.textStorage!) == "let bottom = 1\n")
      precondition(editor.selectedRange() == NSRange(location: 15, length: 0))
      precondition(editor.typingAttributes[RichRun.key("fence")] == nil)

      editor.caretJumpObserver = nil
      win.orderOut(nil)
    }

    // P1: Unified Code/Mermaid/LaTeX card geometry, callout container separation,
    // adjacent block identity, and decoupled source-to-preview spacing.
    do {
      let win = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
      )
      let editor = NativeTextSystem.makeEditor()
      editor.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
      editor.isEditable = true
      editor.isRichText = true
      editor.richEditing = true
      editor.textContainer?.widthTracksTextView = true
      editor.textContainer?.lineFragmentPadding = 0
      win.contentView = editor
      editor.syncTypography(base: HaruDocumentTypography.bodyFont(scale: 1.0))

      // 1. Code, Mermaid source, and LaTeX source share identical outer card geometry.
      let sample = "line 1\nline 2"
      var cardHeights: [String: CGFloat] = [:]
      for lang in ["swift", "mermaid-source", "latex-source"] {
        editor.loadRich("Intro\n\(sample)\nOutro", runs: [
          RichRun(kind: "fence", start: 6, length: sample.utf16.count, value: lang)
        ], embeds: [])
        editor.refreshFormatting()
        let block = NSRange(location: 6, length: sample.utf16.count)
        let card = editor.codeBlockCardRect(for: block, storage: editor.textStorage!, ensureLayout: true)!
        let lastLineCaret = editor.caretSelectionRect(for: NSRange(location: NSMaxRange(block), length: 0))!
        precondition(
          card.maxY - lastLineCaret.maxY >= 8.0,
          "Last line caret in \(lang) lacks bottom padding: card.maxY=\(card.maxY), caret.maxY=\(lastLineCaret.maxY)"
        )
        cardHeights[lang] = card.height
      }
      precondition(
        abs(cardHeights["swift"]! - cardHeights["mermaid-source"]!) < 0.5
          && abs(cardHeights["swift"]! - cardHeights["latex-source"]!) < 0.5,
        "Inconsistent card heights across code/mermaid/latex: \(cardHeights)"
      )

      // 2. Adjacent code blocks with different languages do not merge into one group.
      editor.loadRich("let a = 1\ngraph LR", runs: [
        RichRun(kind: "fence", start: 0, length: 10, value: "swift"),
        RichRun(kind: "fence", start: 10, length: 8, value: "mermaid-source")
      ], embeds: [])
      editor.refreshFormatting()
      let swiftStyle = editor.textStorage!.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle
      let mermaidStyle = editor.textStorage!.attribute(.paragraphStyle, at: 10, effectiveRange: nil) as! NSParagraphStyle
      precondition(swiftStyle.paragraphSpacing > 0, "First adjacent code block lost its lastLine spacing")
      precondition(mermaidStyle.paragraphSpacingBefore > 0, "Second adjacent code block lost its firstLine spacing")

      // 3. Blockquote vs Callout and adjacent independent same-type Callouts stay distinct containers.
      editor.loadRich("Quote line\nNote one\nNote two", runs: [
        RichRun(kind: "quote", start: 0, length: 11, value: "1"),
        RichRun(kind: "quote", start: 11, length: 9, value: "NOTE#a"),
        RichRun(kind: "quote", start: 20, length: 8, value: "NOTE#b")
      ], embeds: [])
      editor.refreshFormatting()
      let quoteStyle = editor.textStorage!.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle
      let noteAStyle = editor.textStorage!.attribute(.paragraphStyle, at: 11, effectiveRange: nil) as! NSParagraphStyle
      let noteBStyle = editor.textStorage!.attribute(.paragraphStyle, at: 20, effectiveRange: nil) as! NSParagraphStyle
      precondition(quoteStyle.firstLineHeadIndent == 18, "Blockquote indent mismatch: \(quoteStyle.firstLineHeadIndent)")
      precondition(
        noteAStyle.firstLineHeadIndent == HaruBlockLayoutMetrics.standard.calloutLeadingIndent,
        "Callout indent mismatch: \(noteAStyle.firstLineHeadIndent)"
      )
      precondition(noteAStyle.paragraphSpacing >= HaruBlockLayoutMetrics.standard.bottomPadding)
      precondition(noteBStyle.paragraphSpacingBefore >= HaruBlockLayoutMetrics.standard.topPadding)
      var spanA = NSRange()
      let idA = editor.textStorage!.attribute(
        Formatting.calloutKind, at: 11, longestEffectiveRange: &spanA,
        in: NSRange(location: 0, length: editor.textStorage!.length)
      ) as? String
      precondition(idA == "NOTE#a" && NSMaxRange(spanA) == 20, "Adjacent same-type callouts merged: \(String(describing: idA)) \(spanA)")

      // 4. Tall Mermaid source transitioning to preview does not retain source-height whitespace.
      let tallMermaid = (1...12).map { "A\($0) --> B\($0)" }.joined(separator: "\n")
      editor.loadRich("Top\n" + tallMermaid + "\nBottom", runs: [
        RichRun(kind: "fence", start: 4, length: tallMermaid.utf16.count + 1, value: "mermaid-source")
      ], embeds: [])
      editor.refreshFormatting()
      editor.setSelectedRange(NSRange(location: 4 + tallMermaid.utf16.count + 1, length: 0))
      editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
      let previewStyle = editor.textStorage!.attribute(.paragraphStyle, at: 4, effectiveRange: nil) as! NSParagraphStyle
      precondition(
        previewStyle.paragraphSpacing < 60,
        "Preview paragraphSpacing was inflated by tall source editor height: \(previewStyle.paragraphSpacing)"
      )

      win.orderOut(nil)
    }

    // P2: Undo/redo across structural block boundaries, resize geometry stability,
    // and edge cases (adjacent same-type blocks, IME composition, selection boundaries).
    do {
      func makeEditor(width: CGFloat = 640, height: CGFloat = 480) -> (NSWindow, ListTextView) {
        let win = NSWindow(
          contentRect: NSRect(x: 0, y: 0, width: width, height: height),
          styleMask: [.titled], backing: .buffered, defer: false
        )
        win.isReleasedWhenClosed = false
        let editor = NativeTextSystem.makeEditor()
        editor.frame = NSRect(x: 0, y: 0, width: width, height: height)
        editor.isEditable = true
        editor.isRichText = true
        editor.richEditing = true
        editor.allowsUndo = true
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.lineFragmentPadding = 0
        win.contentView = editor
        precondition(editor.textLayoutManager?.textContentManager != nil,
          "P2 fixture must attach a TextKit 2 content manager before editing")
        editor.syncTypography(base: HaruDocumentTypography.bodyFont(scale: 1.0))
        return (win, editor)
      }
      func logical(_ editor: ListTextView) -> String {
        HaruBlockSentinel.logicalString(of: editor.textStorage!)
      }

      // A12. A decode cached before a local publication is not proof of live marks.
      for versioned in [true, false] {
        let (win, editor) = makeEditor()
        defer { win.orderOut(nil) }
        let storage = editor.textStorage!
        let body = "red blue"
        precondition(editor.loadRich(body, runs: [], embeds: [], revision: versioned ? 10 : nil))
        editor.replaceRich(NSRange(location: 0, length: 3),
          with: NSAttributedString(string: "red", attributes: [RichRun.key("bold"): "1"]))
        let styled = editor.projection.publication(in: storage)
        precondition(styled.runs.contains { $0.kind == "bold" })
        editor.notePublishedDocument(body: styled.body, runs: styled.runs, embeds: styled.embeds)
        if versioned { editor.notePublishedRevision(11) }
        precondition(editor.loadRich(body, runs: styled.runs, embeds: [], revision: versioned ? 11 : nil))
        if versioned { precondition(!editor.loadRich(body, runs: [], embeds: [], revision: 11)) }
        precondition(editor.loadRich(body, runs: [], embeds: [], revision: versioned ? 12 : nil))
        precondition(editor.currentSemanticRuns().isEmpty && RichDocument.runs(in: storage).isEmpty)
        precondition(editor.projection.publication(in: storage).runs.isEmpty)
        precondition(editor.loadRich(body, runs: styled.runs, embeds: [], revision: versioned ? 13 : nil))
        precondition(RichDocument.runs(in: storage) == styled.runs)
        precondition(editor.projection.publication(in: storage).runs == styled.runs)
      }

      do {
        let (win, editor) = makeEditor()
        defer { win.orderOut(nil) }
        editor.makeAttachment = { HaruEmbedAttachment(embedID: $0, kindRaw: "image") }
        let body = "title\n\u{fffc}"
        for (id, kind, value) in [("a", "heading", "1"), ("b", "url", "https://example.com"),
          ("a", "heading", "1"), ("b", "heading", "1"), ("a", "heading", "1")] {
          let runs = [RichRun(kind: kind, start: 0, length: 5, value: value)]
          let embeds = [DocumentEmbed(offset: 6, id: id)]
          precondition(editor.loadRich(body, runs: runs, embeds: embeds))
          let saved = editor.projection.publication(in: editor.textStorage!)
          precondition(saved.embeds == embeds && saved.runs == runs)
          precondition(RichDocument.runs(in: editor.textStorage!) == runs)
        }
      }

      // A13. Exact UTF-16 offsets must survive normalization in either direction.
      for (short, long) in [("é", "e\u{301}"), ("한", "\u{1112}\u{1161}\u{11ab}")] {
        let (win, editor) = makeEditor()
        defer { win.orderOut(nil) }
        for (index, prefix) in [short, long, short].enumerated() {
          let body = prefix + "abc👩🏽‍💻"
          let mark = RichRun(kind: "bold", start: prefix.utf16.count, length: 3, value: "1")
          precondition(editor.loadRich(body, runs: [mark], embeds: []))
          if index != 0 {
            precondition(editor.selectedRange() == NSRange(location: mark.start + 1, length: 0))
          } else {
            precondition(prefix.utf16.count == 1)
            editor.setSelectedRange(NSRange(location: 2, length: 0))
          }
          precondition(Writing.sameText(logical(editor), body))
          precondition(RichDocument.runs(in: editor.textStorage!) == [mark])
        }
      }
      let combining = Writing.positionMaps(from: "a\u{301}x", to: "b\u{301}x")
      precondition(combining.count == 1 && combining[0].removed == NSRange(location: 0, length: 2)
        && combining[0].insertedLength == 2)

      // A14. Preserve a middle edit, then remap its redo across a second snapshot.
      do {
        let (win, editor) = makeEditor()
        defer { win.orderOut(nil) }
        editor.loadRich("left\nmid\nright", runs: [], embeds: [], revision: 15)
        editor.setSelectedRange(NSRange(location: 8, length: 0))
        editor.insertText("!", replacementRange: editor.selectedRange())
        let local = editor.projection.publication(in: editor.textStorage!)
        precondition(local.body == "left\nmid!\nright")
        editor.loadRich("Lleft\nmid!\nrightR", runs: [], embeds: [], revision: 16)
        precondition(editor.selectedRange() == NSRange(location: 10, length: 0))
        precondition(editor.performSemanticUndo())
        precondition(logical(editor) == "Lleft\nmid\nrightR" && editor.selectedRange().location == 9)
        editor.loadRich("XLleft\nmid\nrightR", runs: [], embeds: [], revision: 17)
        precondition(editor.performSemanticRedo())
        precondition(logical(editor) == "XLleft\nmid!\nrightR" && editor.selectedRange().location == 11)
        editor.loadRich("XLleft\nmid?\nrightR", runs: [], embeds: [], revision: 18)
        precondition(!editor.performSemanticUndo() && logical(editor) == "XLleft\nmid?\nrightR")
      }

      // Another responder can skip the local snapshot. Its older coordinates
      // must not be applied to the shared history a second time.
      do {
        let (win, editor) = makeEditor()
        let (otherWindow, other) = makeEditor()
        defer { win.orderOut(nil); otherWindow.orderOut(nil) }
        let document = EditorSession.DocumentState()
        let id = UUID()
        for view in [editor, other] {
          view.projection.bind(to: document, record: id)
          view.loadRich("abcdef", runs: [], embeds: [])
        }
        editor.setSelectedRange(NSRange(location: 3, length: 0))
        editor.insertText("!", replacementRange: editor.selectedRange())
        _ = editor.projection.publication(in: editor.textStorage!)
        let bold = RichRun(kind: "bold", start: 1, length: 2, value: "1")
        for view in [other, editor] {
          view.loadRich("Xabc!defY", runs: [bold], embeds: [])
        }
        precondition(editor.performSemanticUndo() && logical(editor) == "XabcdefY")
        precondition(RichDocument.runs(in: editor.textStorage!) == [bold])
      }

      // Resource and fraction match both placements. Only the second object's
      // identity survives a fresh projection and a metadata remount.
      do {
        let (win, editor) = makeEditor()
        defer { win.orderOut(nil) }
        let body = "\u{fffc}\n\u{fffc}"
        let embeds = [DocumentEmbed(offset: 0, id: "photo"), DocumentEmbed(offset: 2, id: "photo")]
        let document = EditorSession.DocumentState()
        let blocks = SemanticBlocks(body: body, runs: [], embeds: embeds, previous: nil, edit: nil)
        document.recordProjection(body: body, blocks: blocks)
        let record = UUID()
        editor.projection.bind(to: document, record: record)
        var title = "old"
        editor.makeAttachment = { id in
          let embed = HaruEmbedAttachment(embedID: id, title: title, kindRaw: "image")
          embed.displayFraction = 0.5
          return embed
        }
        editor.loadRich(body, runs: [], embeds: embeds)
        let storage = editor.textStorage!
        func photo(at offset: Int) -> HaruEmbedAttachment {
          storage.attribute(.attachment, at: offset, effectiveRange: nil) as! HaruEmbedAttachment
        }
        let second = photo(at: 2)
        editor.recordAttachmentResize(embed: second, offset: 2, previousFraction: 1, updatedFraction: 0.5)
        title = "new"
        editor.syncEmbeds([(0, "photo"), (2, "photo")])
        precondition(photo(at: 2) !== second)
        editor.undoManager!.undo()
        precondition(photo(at: 0).displayFraction == 0.5 && photo(at: 2).displayFraction == 1)
        editor.undoManager!.redo()
        precondition(photo(at: 2).displayFraction == 0.5)
        // Replacing both objects with identical resources must invalidate the target.
        let replacement = SemanticBlocks(body: body, runs: [], embeds: embeds, previous: nil, edit: nil)
        let id = editor.editorHistory.undoStack.last!.id
        win.contentView = nil
        document.recordProjection(body: body, blocks: replacement)
        let (otherWindow, other) = makeEditor()
        defer { otherWindow.orderOut(nil) }
        other.makeAttachment = editor.makeAttachment
        other.projection.bind(to: document, record: record)
        other.loadRich(body, runs: [], embeds: embeds)
        other.undoManager!.undo()
        let target = other.textStorage!.attribute(.attachment, at: 2, effectiveRange: nil) as! HaruEmbedAttachment
        precondition(other.editorHistory.undoStack.last?.id == id && target.displayFraction == 0.5)
      }

      // The first inverse would succeed, but a stale earlier character must
      // refuse the entire group even when the length and ranges still match.
      do {
        let (win, editor) = makeEditor()
        defer { win.orderOut(nil) }
        editor.loadRich("", runs: [], embeds: [])
        let insertion = NSRange(location: NSNotFound, length: 0)
        editor.insertText("a", replacementRange: insertion)
        editor.insertText("b", replacementRange: insertion)
        let event = editor.editorHistory.undoStack.last!
        precondition(event.operations.count == 2)
        let first = NSRange(location: 0, length: 1)
        editor.textStorage!.replaceCharacters(in: first, with: "x")
        precondition(!editor.performSemanticUndo() && editor.string == "xb")
        precondition(editor.editorHistory.undoStack.last?.id == event.id)
        editor.textStorage!.replaceCharacters(in: first, with: "a")
        precondition(editor.performSemanticUndo() && HaruBlockSentinel.logicalString(of: editor.textStorage!).isEmpty)
        precondition(editor.performSemanticRedo() && editor.string == "ab")
      }

      // A refused replay must leave the event available through the native undo bridge.
      do {
        let (win, editor) = makeEditor()
        defer { win.orderOut(nil) }
        let storage = editor.textStorage!
        let first = NSRange(location: 0, length: 1)
        let second = NSRange(location: 2, length: 1)
        let media = HaruEmbedAttachment(embedID: "photo", kindRaw: "image")
        media.displayFraction = 0.5
        let other = HaruEmbedAttachment(embedID: "other", kindRaw: "image")
        other.displayFraction = 0.5
        editor.loadRich("\u{fffc}\n\u{fffc}", runs: [], embeds: [])
        storage.addAttribute(.attachment, value: media, range: first)
        storage.addAttribute(.attachment, value: other, range: second)
        editor.recordAttachmentResize(embed: media, offset: 0, previousFraction: 1, updatedFraction: 0.5)
        let bridge = editor.undoManager!
        let id = editor.editorHistory.undoStack.last!.id
        _ = editor.takePublication()
        let selection = editor.selectedRange()
        func refused() {
          bridge.undo()
          precondition(editor.editorHistory.undoStack.last?.id == id && !bridge.canRedo)
          precondition(editor.selectedRange() == selection && editor.takePublication() == nil)
          precondition(media.displayFraction == 0.5 && other.displayFraction == 0.5)
        }
        storage.addAttribute(.attachment, value: other, range: first)
        refused()
        let duplicate = HaruEmbedAttachment(embedID: "photo", kindRaw: "image")
        duplicate.displayFraction = 0.5
        storage.addAttribute(.attachment, value: duplicate, range: first)
        refused()
        precondition(duplicate.displayFraction == 0.5)
        storage.addAttribute(.attachment, value: media, range: first)
        storage.addAttribute(.attachment, value: media, range: second)
        refused()
        storage.addAttribute(.attachment, value: other, range: first)
        media.kindRaw = "video"
        refused()
        media.kindRaw = "image"
        bridge.undo()
        precondition(media.displayFraction == 1 && other.displayFraction == 0.5 && bridge.canRedo)
        bridge.redo()
        precondition(media.displayFraction == 0.5)

        // Undo would first delete the first placement, then fail on a missing resize.
        let bookmark = SelectionBookmark(range: editor.selectedRange())
        let deletion = TextReplacementOp(range: NSRange(location: 0, length: 0),
          removed: NSAttributedString(string: ""), inserted: storage.attributedSubstring(from: first))
        let resize = AttachmentResizeChange(occurrence: editor.projection.occurrence(of: other),
          attachmentID: "other", kind: "image", mediaKey: "other",
          offset: 0, previousFraction: 1, updatedFraction: 0.5)
        precondition(editor.editorHistory.record(origin: .userDrag, intent: .resizeAttachment, policy: .isolate,
          operation: .batch([.resizeAttachment(resize), .replaceText(deletion)]),
          selectionBefore: bookmark, selectionAfter: bookmark))
        let before = storage.string
        _ = editor.takePublication()
        bridge.undo()
        precondition(storage.string == before && other.displayFraction == 0.5 && !bridge.canRedo)
        precondition(editor.takePublication() == nil)
      }

      do {
        let (win, editor) = makeEditor()
        defer { win.orderOut(nil) }
        editor.loadRich("/x", runs: [], embeds: [])
        editor.executeSlashStyle(.table, replacing: NSRange(location: 0, length: 2))
        let storage = editor.textStorage!
        let first = NSRange(location: 0, length: 1)
        let original = storage.attribute(.attachment, at: 0, effectiveRange: nil) as! HaruTableAttachment
        let before = original.table
        var after = before
        after.rows[0].cells[0] = HaruTableCell("Updated")
        original.onCommit?(after)
        precondition(original.table == after)
        let id = editor.editorHistory.undoStack.last!.id
        _ = editor.takePublication()
        storage.removeAttribute(.attachment, range: first)
        editor.syncTables(in: first)
        let rebuilt = storage.attribute(.attachment, at: 0, effectiveRange: nil) as! HaruTableAttachment
        precondition(rebuilt.tableID != original.tableID)
        editor.undoManager!.undo()
        precondition(rebuilt.table == after && editor.editorHistory.undoStack.last?.id == id)
        precondition(editor.takePublication() == nil)
        storage.addAttribute(.attachment, value: original, range: first)
        editor.undoManager!.undo()
        precondition(original.table == before)
        editor.undoManager!.redo()
        precondition(original.table == after)
      }

      // 1. Code double-Return escape creates three isolated events and round-trips undo/redo.
      do {
        let (win, editor) = makeEditor()
        defer { win.orderOut(nil) }
        editor.loadRich("let a = 1", runs: [
          RichRun(kind: "fence", start: 0, length: 9, value: "swift")
        ], embeds: [])
        editor.refreshFormatting()
        editor.resetDocumentRevisionTracking()
        editor.setSelectedRange(NSRange(location: 9, length: 0))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        precondition(logical(editor) == "let a = 1\n")
        precondition(editor.typingAttributes[RichRun.key("fence")] as? String == "swift")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        precondition(logical(editor) == "let a = 1\n")
        precondition(
          editor.typingAttributes[RichRun.key("fence")] == nil,
          "Fence leaked into prose after double-Return exit")
        editor.insertText("Prose", replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(logical(editor) == "let a = 1\nProse")
        precondition(editor.selectedRange() == NSRange(location: 15, length: 0))
        precondition(
          editor.editorHistory.undoDepth == 3,
          "Expected 3 isolated events, got \(editor.editorHistory.undoDepth)")
        editor.undoManager?.undo()
        precondition(logical(editor) == "let a = 1\n" && editor.selectedRange() == NSRange(location: 10, length: 0))
        precondition(editor.typingAttributes[RichRun.key("fence")] == nil)
        editor.undoManager?.undo()
        precondition(logical(editor) == "let a = 1\n")
        precondition(
          editor.textStorage!.attribute(RichRun.key("fence"), at: 9, effectiveRange: nil) as? String == "swift",
          "Undoing the block exit must restore the fenced terminator")
        precondition(editor.selectedRange() == NSRange(location: 10, length: 0))
        precondition(editor.typingAttributes[RichRun.key("fence")] as? String == "swift")
        editor.undoManager?.undo()
        precondition(logical(editor) == "let a = 1" && editor.selectedRange() == NSRange(location: 9, length: 0))
        editor.undoManager?.redo()
        precondition(logical(editor) == "let a = 1\n")
        precondition(editor.typingAttributes[RichRun.key("fence")] as? String == "swift")
        editor.undoManager?.redo()
        precondition(
          logical(editor) == "let a = 1\n" && editor.typingAttributes[RichRun.key("fence")] == nil)
        editor.undoManager?.redo()
        precondition(logical(editor) == "let a = 1\nProse" && editor.selectedRange() == NSRange(location: 15, length: 0))
        precondition(editor.typingAttributes[RichRun.key("fence")] == nil)
      }

      // 2. Mermaid and LaTeX source-to-preview transitions undo to the original source and redo to preview.
      for (language, source) in [
        ("mermaid-source", "graph LR\nA --> B"),
        ("latex-source", #"E = mc^2"#),
      ] {
        let (win, editor) = makeEditor()
        defer { win.orderOut(nil) }
        let end = source.utf16.count + 1
        editor.loadRich(source + "\n", runs: [
          RichRun(kind: "fence", start: 0, length: end, value: language)
        ], embeds: [])
        editor.refreshFormatting()
        editor.resetDocumentRevisionTracking()
        editor.setSelectedRange(NSRange(location: end, length: 0))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        precondition(
          WritingObject.read(editor.textStorage!, at: 0)?.0.source == source,
          "Expected rendered preview for \(language)")
        precondition(editor.editorHistory.undoDepth == 1)
        editor.undoManager?.undo()
        precondition(logical(editor) == source + "\n")
        precondition(
          editor.textStorage!.attribute(RichRun.key("fence"), at: 0, effectiveRange: nil) as? String == language)
        precondition(editor.selectedRange() == NSRange(location: end, length: 0))
        precondition(editor.typingAttributes[RichRun.key("fence")] as? String == language)
        editor.undoManager?.redo()
        precondition(WritingObject.read(editor.textStorage!, at: 0)?.0.source == source)
        precondition(editor.editorHistory.redoDepth == 0)
      }

      // 3. Shift-Return retains a newline inside the block and is a single undoable event.
      do {
        let (win, editor) = makeEditor()
        defer { win.orderOut(nil) }
        editor.loadRich("let x = 1", runs: [
          RichRun(kind: "fence", start: 0, length: 9, value: "swift")
        ], embeds: [])
        editor.refreshFormatting()
        editor.resetDocumentRevisionTracking()
        editor.setSelectedRange(NSRange(location: 9, length: 0))
        editor.doCommand(by: #selector(NSResponder.insertLineBreak(_:)))
        precondition(logical(editor) == "let x = 1\n")
        precondition(
          editor.textStorage!.attribute(RichRun.key("fence"), at: 9, effectiveRange: nil) as? String == "swift")
        precondition(editor.typingAttributes[RichRun.key("fence")] as? String == "swift")
        editor.undoManager?.undo()
        precondition(logical(editor) == "let x = 1" && editor.selectedRange() == NSRange(location: 9, length: 0))
      }

      // 4. Callout continuation, middle exit, and undo/redo.
      do {
        let (win, editor) = makeEditor()
        defer { win.orderOut(nil) }
        editor.loadRich("First line\nSecond line", runs: [
          RichRun(kind: "quote", start: 0, length: 22, value: "NOTE"),
          RichRun(kind: "blockId", start: 0, length: 22, value: "callout-a")
        ], embeds: [])
        editor.refreshFormatting()
        editor.resetDocumentRevisionTracking()
        editor.setSelectedRange(NSRange(location: 10, length: 0))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        precondition(logical(editor) == "First line\n\nSecond line")
        precondition(
          editor.textStorage!.attribute(RichRun.key("quote"), at: 12, effectiveRange: nil) != nil,
          "Return inside a callout must continue the container")
        precondition(editor.textStorage!.attribute(RichRun.key("quote"), at: 0, effectiveRange: nil) != nil)
        // Return on the empty middle line exits into plain body prose without needing an empty first line.
        editor.setSelectedRange(NSRange(location: 11, length: 0))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        precondition(logical(editor) == "First line\n\nSecond line")
        precondition(editor.textStorage!.attribute(RichRun.key("quote"), at: 11, effectiveRange: nil) == nil)
        precondition(editor.textStorage!.attribute(RichRun.key("blockId"), at: 11, effectiveRange: nil) == nil)
        precondition(editor.typingAttributes[RichRun.key("quote")] == nil)
        editor.insertText("Middle", replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(logical(editor) == "First line\nMiddle\nSecond line")
        editor.undoManager?.undo()
        precondition(logical(editor) == "First line\n\nSecond line")
        editor.undoManager?.undo()
        precondition(
          editor.textStorage!.attribute(RichRun.key("quote"), at: 11, effectiveRange: nil) != nil,
          "Undoing the callout exit must restore the container line")
        editor.undoManager?.undo()
        precondition(logical(editor) == "First line\nSecond line" && editor.selectedRange() == NSRange(location: 10, length: 0))
        editor.undoManager?.redo()
        editor.undoManager?.redo()
        editor.undoManager?.redo()
        precondition(logical(editor) == "First line\nMiddle\nSecond line")
      }

      // 5. Adjacent same-type callouts keep distinct block identities from blockId anchors.
      do {
        let (win, editor) = makeEditor()
        defer { win.orderOut(nil) }
        editor.loadRich("Alpha\nBeta\nTail", runs: [
          RichRun(kind: "quote", start: 0, length: 6, value: "NOTE"),
          RichRun(kind: "blockId", start: 0, length: 6, value: "ca"),
          RichRun(kind: "quote", start: 6, length: 5, value: "NOTE"),
          RichRun(kind: "blockId", start: 6, length: 5, value: "cb"),
        ], embeds: [])
        editor.refreshFormatting()
        var spanA = NSRange()
        let kindA = editor.textStorage!.attribute(
          Formatting.calloutKind, at: 0, longestEffectiveRange: &spanA,
          in: NSRange(location: 0, length: editor.textStorage!.length)
        ) as? String
        var spanB = NSRange()
        let kindB = editor.textStorage!.attribute(
          Formatting.calloutKind, at: 6, longestEffectiveRange: &spanB,
          in: NSRange(location: 0, length: editor.textStorage!.length)
        ) as? String
        precondition(kindA == "NOTE#ca" && NSMaxRange(spanA) == 6, "Adjacent callout A merged: \(String(describing: kindA)) \(spanA)")
        precondition(kindB == "NOTE#cb" && spanB.location == 6 && NSMaxRange(spanB) == 11, "Adjacent callout B merged: \(String(describing: kindB)) \(spanB)")
        let styleA = editor.textStorage!.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle
        let styleB = editor.textStorage!.attribute(.paragraphStyle, at: 6, effectiveRange: nil) as! NSParagraphStyle
        precondition(styleA.paragraphSpacing > 0 && styleB.paragraphSpacingBefore > 0)
      }

      // 6. Adjacent same-language code blocks keep separate identities, geometry and editing lines.
      do {
        let (win, editor) = makeEditor()
        defer { win.orderOut(nil) }
        let first = "let a = 1\n"
        let second = "let b = 2"
        editor.loadRich(first + second, runs: [
          RichRun(kind: "fence", start: 0, length: first.utf16.count, value: "swift"),
          RichRun(kind: "blockId", start: 0, length: first.utf16.count, value: "blk1"),
          RichRun(kind: "fence", start: first.utf16.count, length: second.utf16.count, value: "swift"),
          RichRun(kind: "blockId", start: first.utf16.count, length: second.utf16.count, value: "blk2"),
        ], embeds: [])
        editor.refreshFormatting()
        let firstStyle = editor.textStorage!.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle
        let secondStyle = editor.textStorage!.attribute(.paragraphStyle, at: first.utf16.count, effectiveRange: nil) as! NSParagraphStyle
        precondition(firstStyle.paragraphSpacing > 0, "First adjacent same-language code block lost its bottom spacing")
        precondition(secondStyle.paragraphSpacingBefore > 0, "Second adjacent same-language code block lost its top spacing")
        editor.resetDocumentRevisionTracking()
        editor.setSelectedRange(NSRange(location: 9, length: 0))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        precondition(logical(editor) == "let a = 1\n\nlet b = 2")
        precondition(
          editor.textStorage!.attribute(RichRun.key("blockId"), at: 9, effectiveRange: nil) as? String == "blk1",
          "New code line must keep its block identity")
        precondition(
          editor.textStorage!.attribute(RichRun.key("blockId"), at: 11, effectiveRange: nil) as? String == "blk2",
          "Second block identity moved unexpectedly")
        let grownLastStyle = editor.textStorage!.attribute(.paragraphStyle, at: 10, effectiveRange: nil) as! NSParagraphStyle
        precondition(grownLastStyle.paragraphSpacing > 0, "Grown first block lost its bottom spacing")
        precondition(editor.editorHistory.undoDepth == 1)
        editor.undoManager?.undo()
        precondition(logical(editor) == first + second)
      }

      // 7. Resize preserves block card bottom padding, selection, typing context and undo/redo.
      do {
        let (win, editor) = makeEditor()
        defer { win.orderOut(nil) }
        let code = "let width = 1"
        let codeStart = 7
        editor.loadRich("Before\n\(code)\nAfter", runs: [
          RichRun(kind: "fence", start: codeStart, length: code.utf16.count, value: "swift")
        ], embeds: [])
        editor.refreshFormatting()
        editor.resetDocumentRevisionTracking()
        let caret = codeStart + code.utf16.count
        editor.setSelectedRange(NSRange(location: caret, length: 0))
        let block = NSRange(location: codeStart, length: code.utf16.count)
        let beforeCard = editor.codeBlockCardRect(for: block, storage: editor.textStorage!, ensureLayout: true)!
        let beforeCaret = editor.caretSelectionRect(for: NSRange(location: caret, length: 0))!
        precondition(beforeCard.maxY - beforeCaret.maxY >= 8, "Before resize: card.maxY=\(beforeCard.maxY) caret.maxY=\(beforeCaret.maxY)")
        win.setContentSize(NSSize(width: 360, height: 420))
        editor.layoutSubtreeIfNeeded()
        let width = editor.textContainer?.size.width ?? 0
        precondition(abs(width - 360) < 2, "Text container width did not follow resize: \(width)")
        let afterCard = editor.codeBlockCardRect(for: block, storage: editor.textStorage!, ensureLayout: true)!
        let afterCaret = editor.caretSelectionRect(for: NSRange(location: caret, length: 0))!
        precondition(afterCard.width <= 361, "Card escaped resized container: \(afterCard.width)")
        precondition(afterCard.maxY - afterCaret.maxY >= 8, "After resize: card.maxY=\(afterCard.maxY) caret.maxY=\(afterCaret.maxY)")
        precondition(editor.selectedRange() == NSRange(location: caret, length: 0))
        editor.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(logical(editor) == "Before\n\(code)x\nAfter")
        precondition(editor.textStorage!.attribute(RichRun.key("fence"), at: caret, effectiveRange: nil) as? String == "swift")
        editor.undoManager?.undo()
        precondition(logical(editor) == "Before\n\(code)\nAfter")
        editor.undoManager?.redo()
        precondition(logical(editor) == "Before\n\(code)x\nAfter")
        // Scale change keeps typography synchronised and code card padding intact.
        let scaled = HaruDocumentTypography.bodyFont(scale: 1.25)
        editor.syncTypography(base: scaled)
        editor.refreshFormatting()
        precondition(editor.font == scaled && editor.defaultParagraphStyle == HaruDocumentTypography.defaultBodyStyle(base: scaled))
        let scaledCard = editor.codeBlockCardRect(for: block, storage: editor.textStorage!, ensureLayout: true)!
        let scaledCaret = editor.caretSelectionRect(for: NSRange(location: caret, length: 0))!
        precondition(scaledCard.maxY - scaledCaret.maxY >= 8, "Scaled card lost bottom padding")
      }

      // 8. Korean IME composition records one atomic event and blocks undo while marked.
      do {
        let (win, editor) = makeEditor()
        defer { win.orderOut(nil) }
        editor.loadRich("Start ", runs: [], embeds: [])
        editor.refreshFormatting()
        editor.resetDocumentRevisionTracking()
        editor.setSelectedRange(NSRange(location: 6, length: 0))
        editor.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0),
          replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(editor.hasMarkedText())
        precondition(!editor.performSemanticUndo(), "Undo must not run during IME composition")
        editor.insertText("한", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.unmarkText()
        precondition(!editor.hasMarkedText())
        precondition(logical(editor) == "Start 한")
        precondition(editor.editorHistory.undoDepth == 1, "Composition must be one history event, got \(editor.editorHistory.undoDepth)")
        editor.undoManager?.undo()
        precondition(logical(editor) == "Start " && editor.selectedRange() == NSRange(location: 6, length: 0))
        editor.undoManager?.redo()
        precondition(logical(editor) == "Start 한")
      }

      // 9. Typing coalesces in one paragraph; selection movement breaks the group.
      do {
        let (win, editor) = makeEditor()
        defer { win.orderOut(nil) }
        editor.loadRich("Alpha\nBeta", runs: [], embeds: [])
        editor.refreshFormatting()
        editor.resetDocumentRevisionTracking()
        editor.setSelectedRange(NSRange(location: 5, length: 0))
        for ch in ["a", "b", "c"] {
          editor.insertText(ch, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        precondition(logical(editor) == "Alphaabc\nBeta")
        precondition(editor.editorHistory.undoDepth == 1, "Expected coalesced typing, got \(editor.editorHistory.undoDepth)")
        editor.setSelectedRange(NSRange(location: 9, length: 0))
        editor.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(logical(editor) == "Alphaabc\nxBeta")
        precondition(editor.editorHistory.undoDepth == 2, "Selection boundary failed to start a new event")
        editor.undoManager?.undo()
        precondition(logical(editor) == "Alphaabc\nBeta" && editor.selectedRange() == NSRange(location: 9, length: 0))
        let serial = editor.layoutEditSerial
        editor.undoManager?.undo()
        precondition(logical(editor) == "Alpha\nBeta" && editor.selectedRange() == NSRange(location: 5, length: 0))
        // The event replays three character operations. Its combined span
        // must exclude the adjacent, unchanged newline.
        let change = editor.layoutChange(since: serial)
        precondition(change?.old == NSRange(location: 5, length: 3) && change?.new == NSRange(location: 5, length: 0),
          "Unexpected semantic deletion span \(String(describing: change))")
        editor.undoManager?.redo()
        precondition(logical(editor) == "Alphaabc\nBeta" && editor.selectedRange() == NSRange(location: 8, length: 0))
        editor.undoManager?.redo()
        precondition(logical(editor) == "Alphaabc\nxBeta" && editor.selectedRange() == NSRange(location: 10, length: 0))
      }

      // 8. Typing the first character inside an empty code/LaTeX/Mermaid block at EOF
      // must keep identical paragraph spacing and document height (0.00 pt shift).
      for language in ["", "latex-source", "mermaid-source"] {
        let editor = NativeTextSystem.makeEditor()
        editor.richEditing = true
        editor.isEditable = true
        editor.baseFont = NSFont.systemFont(ofSize: 14.5)
        editor.textContainer?.size = CGSize(width: 480, height: CGFloat.greatestFiniteMagnitude)
        editor.loadRich("Intro\n\n", runs: [RichRun(kind: "fence", start: 6, length: 1, value: language)], embeds: [])
        editor.setSelectedRange(NSRange(location: 6, length: 0))
        let storage = editor.textStorage!
        let layout = editor.textLayoutManager!
        let beforeSpacing = (storage.attribute(.paragraphStyle, at: 6, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacing
        let beforeHeight = WritingView.fullHeightMeasurement(
          layout: layout, textLength: storage.length, inset: editor.textContainerInset).height
        editor.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        let afterSpacing = (storage.attribute(.paragraphStyle, at: 6, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacing
        let afterHeight = WritingView.fullHeightMeasurement(
          layout: layout, textLength: storage.length, inset: editor.textContainerInset).height
        precondition(beforeSpacing == afterSpacing,
          "Code block (\(language)) paragraphSpacing shifted from \(String(describing: beforeSpacing)) to \(String(describing: afterSpacing))")
        precondition(abs(beforeHeight - afterHeight) < 0.01,
          "Code block (\(language)) document height shifted from \(beforeHeight) to \(afterHeight)")
      }

      print("PASS P2 editor interactions: block escape undo/redo, source preview transitions, callout identity, adjacent code block identity, resize geometry, IME composition, and coalescing")
    }

    print("PASS audit regressions (10/10): prepared copy, media stability, clipboard embeds, table boundaries, semantic cells, Cmd+V validation, caret semantics, atomic slash, standalone URLs, in-place formatting")
  }
}

extension Lists {
  @MainActor private static func checkAttachmentLayout() {
    let font = NSFont.systemFont(ofSize: 16)
    let proposal = AttachmentProposal(lineWidth: 500, font: font)
    let image = HaruEmbedAttachment(embedID: "layout-image", kindRaw: "image", aspectRatio: 2)
    image.displayFraction = 0.5
    let measure = image.measureAttachment(proposal)
    precondition(measure.reserved.size == CGSize(width: 496, height: 138))
    precondition(measure.content.size == CGSize(width: 236, height: 118))
    precondition(measure.controls.contains(measure.interaction) && measure.interaction.contains(measure.content))
    precondition(!measure.interaction.contains(CGPoint(x: 4, y: 60)))
    let video = HaruEmbedAttachment(embedID: "video", kindRaw: "video")
    precondition(video.measureAttachment(proposal).reserved.height == 286)
    let audio = HaruEmbedAttachment(embedID: "audio", kindRaw: "audio")
    precondition(audio.measureAttachment(proposal).reserved.size == CGSize(width: 380, height: 82))
    audio.transcript = "Transcript"
    precondition(audio.measureAttachment(proposal).reserved.height == 114)
    let link = HaruEmbedAttachment(embedID: "link", kindRaw: "bookmark")
    let pdf = HaruEmbedAttachment(embedID: "pdf", kindRaw: "pdf")
    precondition(link.measureAttachment(proposal).reserved.height == 92)
    precondition(pdf.measureAttachment(proposal).reserved.size == CGSize(width: 380, height: 78))
    link.expanded = true
    pdf.expanded = true
    precondition(link.measureAttachment(proposal).reserved.height == 440)
    precondition(pdf.measureAttachment(proposal).reserved.size == CGSize(width: 496, height: 480))
    let entity = HaruEmbedAttachment(embedID: "plain", kindRaw: "entity")
    precondition(entity.measureAttachment(proposal).reserved.minY == font.descender)
    let block = HaruTableBlock.fromMarkdown("| A | B |\n| --- | --- |\n| One | Two |")!
    let table = HaruTableAttachment(table: block, baseFont: font)
    let grid = table.measureAttachment(proposal)
    precondition(grid.content.minY == HaruTableLayout.topRailHeight)
    precondition(grid.content.maxY + HaruTableLayout.bottomReserve(editable: true) == grid.reserved.height)
    table.isEditable = false
    let readOnly = table.measureAttachment(proposal)
    precondition(readOnly.content.height == readOnly.reserved.height)

    let editor = NativeTextSystem.makeEditor()
    editor.isEditable = true
    editor.baseFont = font
    editor.makeAttachment = { _ in image }
    editor.loadRich("\u{fffc}", runs: [], embeds: [DocumentEmbed(offset: 0, id: image.embedID)])
    editor.measuredAttachment(image, proposal: proposal, measurement: measure)
    var notifications = 0
    editor.onMediaLayout = { notifications += 1 }
    let revision = editor.layoutRevision
    image.displayFraction = 0.8
    image.onReflow?()
    image.onReflow?()
    precondition(editor.layoutRevision == revision + 1)
    editor.flushAttachmentLayout()
    precondition(notifications == 1)
    image.onReflow?()
    editor.flushAttachmentLayout()
    precondition(notifications == 1, "Unchanged heights must not resize the outer editor")
    let depth = editor.editorHistory.undoDepth
    image.onResizeBegin?()
    image.displayFraction = 0.4
    editor.isEditable = false
    image.onResize?(0.4)
    precondition(image.displayFraction == 0.8 && editor.editorHistory.undoDepth == depth)
    editor.isEditable = true
    editor.allowsUndo = true
    var fractions: [Double] = []
    image.updateDraftFraction = { fractions.append($0) }
    image.onResizeBegin?()
    image.displayFraction = 0.4
    image.onResize?(0.4)
    image.onResize?(0.4)
    precondition(fractions == [0.4] && editor.editorHistory.undoDepth == depth + 1)
    precondition(editor.performSemanticUndo() && editor.performSemanticRedo())
    precondition(fractions == [0.4, 0.8, 0.4])
  }
}
