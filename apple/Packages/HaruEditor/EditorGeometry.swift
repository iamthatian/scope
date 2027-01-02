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
    let custom = layout as? HaruTextLayoutManager
    let querying = custom?.queryingNativeGeometry ?? false
    custom?.queryingNativeGeometry = true
    defer { custom?.queryingNativeGeometry = querying }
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

  /// One already laid-out row. Its typographic box includes line spacing,
  /// while the glyph baseline is the anchor for text and marker painting.
  struct VisualLine {
    let range: NSRange
    let bounds: NSRect
    let baseline: CGFloat
    let font: NSFont
    private let line: NSTextLineFragment

    func insertionX(at offset: Int) -> CGFloat {
      bounds.minX + line.locationForCharacter(at: line.characterRange.location + offset - range.location).x
    }

    var capCenter: CGFloat { baseline - font.capHeight / 2 }
    var textCenter: CGFloat { baseline - (font.ascender + font.descender) / 2 }

    init(_ line: NSTextLineFragment, in fragment: NSTextLayoutFragment,
      origin: NSPoint, baseOffset: Int, font: NSFont) {
      let frame = fragment.layoutFragmentFrame
      range = NSRange(location: baseOffset + line.characterRange.location, length: line.characterRange.length)
      bounds = line.typographicBounds.offsetBy(dx: origin.x + frame.minX, dy: origin.y + frame.minY)
      baseline = bounds.minY + line.glyphOrigin.y
      self.line = line
      self.font = font
    }
  }

  /// Never force layout from decoration or hover. At EOF the extra row
  /// belongs to the preceding fragment, even though its range is empty.
  func visualLine(at offset: Int, affinity: NSSelectionAffinity = .downstream) -> VisualLine? {
    Self.visualLine(in: editor, at: offset, affinity: affinity)
  }

  static func visualLine(in editor: NSTextView, at offset: Int,
    affinity: NSSelectionAffinity = .downstream) -> VisualLine? {
    guard let storage = editor.textStorage, offset >= 0, offset <= storage.length,
      let layout = editor.textLayoutManager, let manager = layout.textContentManager else { return nil }
    let probe = offset > 0 && (offset == storage.length || affinity == .upstream) ? offset - 1 : offset
    guard let location = manager.location(manager.documentRange.location, offsetBy: probe),
      let fragment = layout.textLayoutFragment(for: location), fragment.state == .layoutAvailable
    else { return nil }
    let base = manager.offset(from: manager.documentRange.location, to: fragment.rangeInElement.location)
    let rows = fragment.textLineFragments
    let atEnd = affinity == .downstream && offset == storage.length
    let extra = atEnd && rows.last?.characterRange.length == 0
    if atEnd && !extra && (offset == 0 || storage.mutableString.character(at: offset - 1) == 10) {
      return nil
    }
    guard let row = extra ? rows.last : rows.first(where: { NSLocationInRange(probe - base, $0.characterRange) })
    else { return nil }
    let runFont = !extra && probe < storage.length
      ? storage.attribute(.font, at: probe, effectiveRange: nil) as? NSFont : nil
    let marker = !extra && probe < storage.length &&
      storage.attribute(Formatting.checkMarker, at: probe, effectiveRange: nil) != nil
    let baseFont = (editor as? ListTextView)?.baseFont
    guard let font = (marker ? baseFont : runFont)
      ?? editor.typingAttributes[.font] as? NSFont ?? baseFont ?? editor.font
    else { return nil }
    return VisualLine(row, in: fragment, origin: editor.textContainerOrigin, baseOffset: base, font: font)
  }

  func inlineIconRect(at index: Int, font: NSFont) -> NSRect? {
    guard let layout = editor.textLayoutManager, let manager = layout.textContentManager,
      let start = manager.location(manager.documentRange.location, offsetBy: index),
      let end = manager.location(start, offsetBy: 1),
      let range = NSTextRange(location: start, end: end)
    else { return nil }
    var rect: NSRect?
    let origin = editor.textContainerOrigin
    let marker = editor.textStorage?.attribute(Formatting.checkMarker, at: index, effectiveRange: nil) != nil
    let markerCenter = marker ? visualLine(at: index)?.capCenter : nil
    layout.enumerateTextSegments(in: range, type: .standard, options: .rangeNotRequired) {
      _, frame, baseline, _ in
      let side = ceil(font.pointSize)
      // Checkboxes use a hidden, tiny marker run. Align its icon to the
      // visible row's baseline and the body font used to size the icon.
      let y = markerCenter ?? (origin.y + frame.minY + baseline - font.capHeight / 2)
      rect = NSRect(x: origin.x + frame.minX, y: y - side / 2, width: side, height: side)
      return false
    }
    return rect
  }
}

extension ListTextView {
  var geometry: EditorGeometry { EditorGeometry(editor: self) }
}
