import AppKit

/// A short-lived query adapter. Read the current TextKit graph on every call.
/// All returned rectangles use editor coordinates, including textContainerOrigin.
@MainActor
struct EditorGeometry {
  let editor: ListTextView

  func caretSelectionRect(for range: NSRange) -> NSRect? {
    guard let layout = editor.textLayoutManager, let content = layout.textContentManager else {
      return nil
    }
    let length = editor.textStorage?.length ?? 0
    let startOffset = min(max(0, range.location), length)
    let endOffset = min(max(startOffset, NSMaxRange(range)), length)
    guard let startLoc = content.location(content.documentRange.location, offsetBy: startOffset),
      let endLoc = content.location(content.documentRange.location, offsetBy: endOffset),
      let textRange = NSTextRange(location: startLoc, end: endLoc)
    else { return nil }
    layout.ensureLayout(for: textRange)
    if startOffset == length {
      layout.enumerateTextLayoutFragments(
        from: startLoc, options: [.ensuresLayout, .ensuresExtraLineFragment]
      ) { _ in false }
    }
    let origin = editor.textContainerOrigin
    var rect = NSRect.null
    layout.enumerateTextSegments(in: textRange, type: .selection, options: .rangeNotRequired) { _, seg, _, _ in
      guard !seg.isNull else { return true }
      let shifted = seg.offsetBy(dx: origin.x, dy: origin.y)
      rect = rect.isNull ? shifted : rect.union(shifted)
      return range.length > 0
    }
    return rect.isNull ? nil : rect
  }

  func blockBounds(for range: NSRange, ensureLayout: Bool = true) -> NSRect? {
    let trace = HaruEditorTrace.begin("blockBounds")
    defer { trace.end() }
    HaruEditorTrace.count("blockBounds.calls")
    if ensureLayout { HaruEditorTrace.count("blockBounds.forcedLayouts") }
    guard range.length > 0,
      let layout = editor.textLayoutManager, let manager = layout.textContentManager,
      let startLoc = manager.location(manager.documentRange.location, offsetBy: range.location),
      let endLoc = manager.location(startLoc, offsetBy: range.length)
    else { return nil }
    var unionRect = NSRect.null
    let origin = editor.textContainerOrigin
    layout.enumerateTextLayoutFragments(
      from: startLoc, options: ensureLayout ? [.ensuresLayout] : []
    ) { fragment in
      let fragRange = fragment.rangeInElement
      if fragRange.location.compare(endLoc) != .orderedAscending { return false }
      if fragRange.endLocation.compare(startLoc) == .orderedDescending {
        var r = fragment.layoutFragmentFrame
        r.origin.x += origin.x
        r.origin.y += origin.y
        unionRect = unionRect.isNull ? r : unionRect.union(r)
      }
      return true
    }
    return unionRect.isNull ? nil : unionRect
  }

  func firstVisualLineRect(for range: NSRange, in storage: NSTextStorage) -> NSRect? {
    let origin = editor.textContainerOrigin
    if range.location < storage.length, let layout = editor.textLayoutManager,
      let manager = layout.textContentManager,
      let loc = manager.location(manager.documentRange.location, offsetBy: range.location),
      let fragment = layout.textLayoutFragment(for: loc),
      let line = fragment.textLineFragments.first
    {
      let frame = fragment.layoutFragmentFrame
      let lineBounds = line.typographicBounds
      return NSRect(
        x: origin.x + frame.minX + lineBounds.minX,
        y: origin.y + frame.minY + lineBounds.minY,
        width: max(1, lineBounds.width),
        height: max(1, lineBounds.height)
      )
    }
    return nil
  }
}

extension ListTextView {
  var geometry: EditorGeometry { EditorGeometry(editor: self) }
}
