import AppKit

@main
struct Lists {
  @MainActor static func main() {
    _ = NSApplication.shared
    let view = ListTextView(usingTextLayoutManager: true)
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
    reset("# a\nsecret\n# b", after: "#")
    view.toggleFold()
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
    precondition(starts() == [0, 11], "Unexpected folded offsets \(starts())")
    expect("# a\nsecret\n# b")
    view.navigate("secret", first: true)
    precondition(starts() == [0, 4, 11])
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
    let markers = Formatting.CaretMarkers()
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
    reset("1. a")
    view.doCommand(by: #selector(NSResponder.insertLineBreak(_:)))
    type("b")
    view.doCommand(by: enter)
    expect("1. a\u{2028}b\n2. ")
    reset("• item")
    view.prefixLine("1. ")
    expect("1. item")
    view.prefixLine("1. ")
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
    precondition(Formatting.markdown(html: Data("<i>한글</i><br>👩🏽‍💻".utf8)) == "*한글*\n👩🏽‍💻")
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
    print("PASS AppKit list shortcuts, IME composition, bidi selection and commands")
  }
}
