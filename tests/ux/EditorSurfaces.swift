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
