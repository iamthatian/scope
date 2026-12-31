import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor private func checkControls() {
  let container = MediaPreviewContainer(frame: CGRect(x: 0, y: 0, width: 624, height: 220))
  var fraction: CGFloat = 0.5
  container.fraction = { fraction }
  let card = PlatformView(frame: .zero)
  container.addSubview(card)
  container.placeCard()
  precondition(container.metrics.height(aspect: 1.5) == 220)
  precondition(card.frame == CGRect(x: 156, y: 4, width: 312, height: 212))
  fraction = 1
  container.placeCard()
  precondition(card.frame.width == 612)
  container.frame.size.width = 114
  container.placeCard()
  precondition(container.metrics.width == 90 && card.frame.width == 102)
  let image = CGContext(data: nil, width: 100, height: 60, bitsPerComponent: 8, bytesPerRow: 400,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
  let canvas = MediaPreviewImage.Canvas(frame: card.bounds)
  canvas.install()
  canvas.display(MediaPreviewImage(image: image))
  precondition(canvas.bitmap.contentsGravity == .resizeAspect)
  canvas.display(MediaPreviewImage(image: image, fill: true))
  precondition(canvas.bitmap.contentsGravity == .resizeAspectFill && canvas.bitmap.contents as AnyObject? === image)

  var actions = [String]()
  func row(_ title: String, remove: Bool) -> RelationshipRow {
    RelationshipRow(destination: NativeChoice(label: title, title: title, action: { actions.append(title) }),
      badge: "Cycle", remove: remove ? NativeChoice(label: "Remove", title: "", symbol: "xmark",
        action: { actions.append("remove " + title) }) : nil)
  }
  let controls = row("Old", remove: true).makeCoordinator()
  controls.update(row("Old", remove: true), enabled: true)
  controls.update(row("New", remove: true), enabled: true)
  controls.open.activate()
  controls.unlink.activate()
  precondition(actions == ["New", "remove New"])
  controls.update(row("Other", remove: false), enabled: false)
  precondition(!controls.open.isEnabled && controls.unlink.isHidden)
  controls.unlink.activate()
  precondition(actions.count == 2)
  print("PASS native attachment layout, image reuse and relationship actions")
}

#if os(macOS)
@main struct EditorSurfaces {
  @MainActor static func main() async {
    _ = NSApplication.shared
    checkControls()
    let window = NSWindow(contentRect: NSRect(x: -3000, y: 100, width: 500, height: 300),
      styleMask: .borderless, backing: .buffered, defer: false)
    let editor = ListTextView(usingTextLayoutManager: true)
    editor.frame = CGRect(x: 0, y: 0, width: 500, height: 180)
    editor.isRichText = true
    editor.allowsUndo = true
    let original = "🌱 red red"
    editor.string = original
    window.contentView!.addSubview(editor)
    let bar = DocumentFindView(frame: CGRect(x: 0, y: 185, width: 320, height: 66))
    window.contentView!.addSubview(bar)
    let model = DocumentFindSession()
    model.currentTextProvider = { (editor.string, editor.documentRevision, 0) }
    model.onReplaceAll = { ranges, text, revision in
      precondition(editor.replaceAllSearchMatches(ranges, with: text, expectedRevision: revision))
    }
    model.open(initialQuery: "red", showReplace: true)
    bar.update(model, tint: .systemBlue)
    bar.layoutSubtreeIfNeeded()
    try? await Task.sleep(for: .milliseconds(80))
    precondition(model.matches.count == 2 && bar.measure(320).height == 66)
    precondition(window.makeFirstResponder(bar.query))
    let field = bar.query.currentEditor() as! NSTextView
    field.setSelectedRange(NSRange(location: 1, length: 0))
    precondition(bar.query.onCommand?(.next) == true && model.activeIndex == 1)
    bar.update(model, tint: .systemBlue)
    precondition(field.selectedRange().location == 1)
    field.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 0, length: 3))
    precondition(field.hasMarkedText())
    bar.update(model, tint: .systemBlue)
    precondition(field.hasMarkedText() && field.string == "한")
    field.unmarkText()
    precondition(window.makeFirstResponder(editor))
    editor.setSelectedRange(NSRange(location: original.utf16.count, length: 0))
    model.open(initialQuery: "red", showReplace: true)
    bar.replacement.onTextChanged?("blue")
    let undo = editor.undoManager!
    undo.removeAllActions()
    undo.groupsByEvent = false
    undo.beginUndoGrouping()
    model.replaceAll()
    undo.endUndoGrouping()
    precondition(editor.string == "🌱 blue blue" && editor.selectedRange().location == editor.string.utf16.count)
    undo.undo()
    precondition(editor.string == original)
    undo.redo()
    precondition(editor.string == "🌱 blue blue")
    undo.groupsByEvent = true
    model.query = "["
    model.options.regularExpression = true
    model.optionsChanged()
    bar.update(model, tint: .systemBlue)
    precondition(model.regexError != nil && bar.measure(260).height > 66)
    model.canReplace = false
    bar.update(model, tint: .systemBlue)
    precondition(bar.replacement.isHiddenOrHasHiddenAncestor)
    precondition(bar.query.onCommand?(.dismiss) == true && !model.isPresented)
    print("PASS AppKit Find, marked text, caret, regex validation, Replace All, undo and redo")
    checkBlockModelInvariants(window: window)
  }

  @MainActor private static func checkBlockModelInvariants(window: NSWindow) {
    let editor = ListTextView(usingTextLayoutManager: true)
    editor.frame = CGRect(x: 0, y: 0, width: 520, height: 300)
    editor.isRichText = true
    editor.allowsUndo = true
    editor.baseFont = NSFont.systemFont(ofSize: 15)
    editor.textContainer?.size = CGSize(width: 520, height: CGFloat.greatestFiniteMagnitude)
    editor.textContainer?.lineFragmentPadding = 0
    window.contentView!.addSubview(editor)
    precondition(window.makeFirstResponder(editor))

    // 1. Zero-shift trailing empty line (0.0 pt delta between empty trailing line, typed 'd', deleted 'd', and Hangul IME)
    let baseText = "Currently right click is our own thing.\n\n"
    editor.loadRich(baseText, runs: [], embeds: [])
    let storage = editor.textStorage!
    let layout = editor.textLayoutManager!
    precondition(HaruBlockSentinel.hasSentinel(in: storage), "Trailing empty line should have view-only sentinel")
    precondition(HaruBlockSentinel.logicalLength(of: storage) == baseText.utf16.count)
    precondition(editor.projection.publication(in: storage).body == baseText, "Sentinel must never leak into published body")
    precondition(!editor.projection.publication(in: storage).body.contains("\u{200B}"))

    // Caret clamping: attempting to place caret past logicalLength clamps before sentinel.
    editor.setSelectedRange(NSRange(location: storage.length, length: 0))
    precondition(editor.selectedRange().location == baseText.utf16.count, "Caret must clamp before sentinel")
    let emptyHeight = WritingView.fullHeightMeasurement(layout: layout, textLength: storage.length, inset: editor.textContainerInset).height
    let emptyCaretRect = editor.caretSelectionRect(for: editor.selectedRange())!

    // Type 'd' on the trailing empty line: caret minY and document height must shift by 0.0 pt!
    editor.insertText("d", replacementRange: editor.selectedRange())
    precondition(!HaruBlockSentinel.hasSentinel(in: storage), "Sentinel must be removed once text is typed")
    precondition(editor.projection.publication(in: storage).body == baseText + "d")
    let typedHeight = WritingView.fullHeightMeasurement(layout: layout, textLength: storage.length, inset: editor.textContainerInset).height
    let typedCaretRect = editor.caretSelectionRect(for: editor.selectedRange())!
    precondition(abs(typedCaretRect.minY - emptyCaretRect.minY) < 0.5,
      "Caret shifted vertically on typing first char: empty=\(emptyCaretRect.minY) typed=\(typedCaretRect.minY)")
    precondition(abs(typedHeight - emptyHeight) < 0.5,
      "Editor height shifted on typing first char: empty=\(emptyHeight) typed=\(typedHeight)")

    // Delete 'd': sentinel returns, geometry stays identical (0.0 pt shift).
    editor.deleteBackward(nil)
    precondition(HaruBlockSentinel.hasSentinel(in: storage), "Sentinel must return when trailing line becomes empty again")
    precondition(editor.projection.publication(in: storage).body == baseText)
    let deletedHeight = WritingView.fullHeightMeasurement(layout: layout, textLength: storage.length, inset: editor.textContainerInset).height
    let deletedCaretRect = editor.caretSelectionRect(for: editor.selectedRange())!
    precondition(abs(deletedCaretRect.minY - emptyCaretRect.minY) < 0.5,
      "Caret shifted vertically on deleting char: empty=\(emptyCaretRect.minY) deleted=\(deletedCaretRect.minY)")
    precondition(abs(deletedHeight - emptyHeight) < 0.5,
      "Editor height shifted on deleting char: empty=\(emptyHeight) deleted=\(deletedHeight)")

    // Hangul IME composition on trailing empty line: sentinel stripped during marked text, restored on cancel/delete, 0 pt shift.
    editor.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    precondition(editor.hasMarkedText() && !HaruBlockSentinel.hasSentinel(in: storage))
    let imeHeight = WritingView.fullHeightMeasurement(layout: layout, textLength: storage.length, inset: editor.textContainerInset).height
    precondition(abs(imeHeight - emptyHeight) < 0.5,
      "Editor height shifted during Hangul IME: empty=\(emptyHeight) ime=\(imeHeight)")
    editor.insertText("한", replacementRange: NSRange(location: NSNotFound, length: 0))
    precondition(!editor.hasMarkedText() && editor.projection.publication(in: storage).body == baseText + "한")

    // Clipboard copy must never leak sentinel.
    editor.loadRich(baseText, runs: [], embeds: [])
    editor.setSelectedRange(NSRange(location: 0, length: storage.length))
    precondition(editor.selectedRange().length == baseText.utf16.count, "Select All must exclude sentinel")
    let stripped = HaruBlockSentinel.strip(from: storage)
    precondition(stripped.string == baseText && !stripped.string.contains("\u{200B}"))

    // 2. Single-gap drag-and-drop over empty lines (BlockDropResolver)
    let dropDoc = NSMutableAttributedString(string: "Alpha\n\n\nBeta\n\u{fffc}\nGamma")
    let blocks = BlockDropResolver.visualBlocks(in: dropDoc, logicalLength: dropDoc.length)
    precondition(blocks.filter { !$0.isEmpty }.count == 4, "Should have 4 non-empty visual blocks")
    // Provide synthetic non-overlapping Y rects for the 4 non-empty blocks: [0..20], [50..70], [80..180], [190..210].
    let yMap: [Int: CGRect] = [
      0: CGRect(x: 0, y: 0, width: 400, height: 20),
      8: CGRect(x: 0, y: 50, width: 400, height: 20),
      13: CGRect(x: 0, y: 80, width: 400, height: 100),
      15: CGRect(x: 0, y: 190, width: 400, height: 20),
    ]
    let sourceBlock = NSRange(location: 13, length: 2) // "\u{fffc}\n"
    // Hovering anywhere in the big gap between Alpha (0..20) and Beta (50..70) — across 2 empty newlines —
    // must resolve to ONE single canonical drop gap!
    let gapTop = BlockDropResolver.resolveDropGap(at: 25, sourceBlock: sourceBlock, in: dropDoc, logicalLength: dropDoc.length) { yMap[$0.location] }
    let gapMid = BlockDropResolver.resolveDropGap(at: 35, sourceBlock: sourceBlock, in: dropDoc, logicalLength: dropDoc.length) { yMap[$0.location] }
    let gapBot = BlockDropResolver.resolveDropGap(at: 48, sourceBlock: sourceBlock, in: dropDoc, logicalLength: dropDoc.length) { yMap[$0.location] }
    precondition(gapTop != nil && gapTop == gapMid && gapMid == gapBot,
      "Empty lines between blocks must collapse to one single drop gap")
    // Hovering immediately before or after the dragged source block itself must be a no-op (nil).
    let noOpBefore = BlockDropResolver.resolveDropGap(at: 75, sourceBlock: sourceBlock, in: dropDoc, logicalLength: dropDoc.length) { yMap[$0.location] }
    let noOpAfter = BlockDropResolver.resolveDropGap(at: 185, sourceBlock: sourceBlock, in: dropDoc, logicalLength: dropDoc.length) { yMap[$0.location] }
    precondition(noOpBefore == nil && noOpAfter == nil, "Adjacent no-op gaps around source block must return nil")

    // 3. Callout Enter-Enter exit & Backspace re-entry (BlockCommands — Linear Clip 3 parity)
    let bodyAttrs = HaruDocumentTypography.defaultTypingAttributes(base: NSFont.systemFont(ofSize: 15))
    let calloutDoc = NSMutableAttributedString(string: "test\n\nNextBlock")
    calloutDoc.addAttribute(RichRun.key("quote"), value: "NOTE", range: NSRange(location: 0, length: 6)) // "test\n\n"
    // Pressing Return on the empty trailing line (offset 5) lifts it cleanly out of the callout.
    let exitPatch = BlockCommands.calloutReturn(in: calloutDoc, logicalLength: calloutDoc.length,
      selection: NSRange(location: 5, length: 0), bodyAttributes: bodyAttrs)
    precondition(exitPatch != nil, "Return on empty trailing callout line must lift out of callout")
    calloutDoc.replaceCharacters(in: exitPatch!.range, with: exitPatch!.content)
    precondition(calloutDoc.string == "test\n\nNextBlock")
    precondition(calloutDoc.attribute(RichRun.key("quote"), at: 5, effectiveRange: nil) == nil,
      "Exited paragraph must not retain quote attribute")
    precondition(calloutDoc.attribute(RichRun.key("quote"), at: 4, effectiveRange: nil) == nil,
      "Separating newline must not keep quote attribute")
    // Now Backspace at offset 5 (empty paragraph after callout) deletes the empty paragraph and
    // returns caret to end of "test" (offset 4) WITHOUT fusing "NextBlock" into the callout!
    let backPatch = BlockCommands.containerBackspace(in: calloutDoc, logicalLength: calloutDoc.length,
      selection: NSRange(location: 5, length: 0), bodyAttributes: bodyAttrs)
    precondition(backPatch != nil, "Backspace on empty paragraph after callout must delete empty paragraph")
    calloutDoc.replaceCharacters(in: backPatch!.range, with: backPatch!.content)
    precondition(calloutDoc.string == "test\nNextBlock" && backPatch!.selection.location == 4,
      "Backspace must return caret to end of callout without fusing NextBlock: got '\(calloutDoc.string)' sel=\(backPatch!.selection)")

    // 4. Unified BlockSearchIndex across flat prose, collapsed HaruTableBlock cells, equations, diagrams, and embeds
    let tableBlock = HaruTableBlock(
      alignments: [.left, .right],
      header: HaruTableRow([HaruTableCell(text: "Metric"), HaruTableCell(text: "Target")]),
      rows: [HaruTableRow([HaruTableCell(text: "FrameBudget"), HaruTableCell(text: "8.33ms")])]
    )
    let searchStorage = NSMutableAttributedString(string: "Target prose\n\u{fffc}\n\u{fffc}\n\u{fffc}\n")
    searchStorage.addAttribute(RichRun.key("payload"), value: HaruTablePayload(table: tableBlock, encoded: "{}"), range: NSRange(location: 13, length: 1))
    searchStorage.addAttribute(RichRun.key("payload"), value: "\"E = mc^2 Target\"", range: NSRange(location: 15, length: 1))
    searchStorage.addAttribute(RichRun.key("math"), value: "tex", range: NSRange(location: 15, length: 1))
    let embedAtt = HaruEmbedAttachment(embedID: "emb-1", title: "TargetSpec.pdf", kindRaw: "pdf")
    searchStorage.addAttribute(.attachment, value: embedAtt, range: NSRange(location: 17, length: 1))
    if case .success(let hits) = BlockSearchIndex.search(query: "target", in: searchStorage) {
      precondition(hits.count == 4, "Expected 4 unified hits (prose + table cell + equation + embed title), got \(hits.count)")
      guard case .text(let r0) = hits[0].target, r0 == NSRange(location: 0, length: 6) else {
        preconditionFailure("Hit 0 should be prose text")
      }
      guard case .tableCell(let tOff, let row, let col, _) = hits[1].target, tOff == 13, row == 0, col == 1 else {
        preconditionFailure("Hit 1 should be table header col 1")
      }
      guard case .objectSource(let oOff, let kind, _) = hits[2].target, oOff == 15, kind == .equation else {
        preconditionFailure("Hit 2 should be equation source")
      }
      guard case .embedTitle(let eOff, _, _) = hits[3].target, eOff == 17 else {
        preconditionFailure("Hit 3 should be embed title")
      }
    } else {
      preconditionFailure("Unified BlockSearchIndex.search failed")
    }

    // 5. BlockSchema & BlockSelection & universal moveVisualBlock (moving a paragraph block)
    precondition(BlockSchema.spec(for: .quote).exitsOnDoubleReturn)
    precondition(BlockSchema.spec(for: .table).isAtomic && BlockSchema.spec(for: .table).isContainer)
    let nodeSel = BlockSelection.resolve(selection: NSRange(location: 17, length: 1), in: searchStorage)
    precondition(nodeSel == .node(range: NSRange(location: 17, length: 1), kind: .media))
    editor.loadRich("First\nSecond\nThird", runs: [], embeds: [])
    editor.moveVisualBlock(NSRange(location: 0, length: 6), to: 18) // Move "First\n" to end
    precondition(HaruBlockSentinel.logicalString(of: editor.textStorage!) == "Second\nThird\nFirst",
      "Expected 'Second\\nThird\\nFirst', got '\(HaruBlockSentinel.logicalString(of: editor.textStorage!))'")

    print("PASS block model: 0pt trailing shift, Hangul IME, single-gap drag/drop, callout exit/re-entry, unified block search, schema & universal move")
  }
}
#else
@main struct EditorSurfaces: App {
  var body: some Scene {
    WindowGroup {
      Text("Editor checks").task { @MainActor in
        checkControls()
        fflush(stdout)
        exit(0)
      }
    }
  }
}
#endif
