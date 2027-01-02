import AppKit

@MainActor
struct EditorCoordinates {
  let editor: ListTextView

  func local(fromWindow point: NSPoint) -> NSPoint { editor.convert(point, from: nil) }
  func convert(_ rect: NSRect, to host: NSView) -> NSRect { editor.convert(rect, to: host) }

  func containerRect(_ rect: NSRect) -> NSRect {
    let origin = editor.textContainerOrigin
    return rect.offsetBy(dx: -origin.x, dy: -origin.y)
  }
}

/// A short-lived query adapter. Read the current TextKit graph on every call.
/// All returned rectangles use editor coordinates, including textContainerOrigin.
@MainActor
struct EditorGeometry {
  let editor: ListTextView

  var coordinates: EditorCoordinates { EditorCoordinates(editor: editor) }

  func insertionOffset(at point: NSPoint) -> Int? {
    guard point.x.isFinite, point.y.isFinite, let storage = editor.textStorage else { return nil }
    let offset = editor.characterIndexForInsertion(at: point)
    return (0...storage.length).contains(offset) ? offset : nil
  }

  /// Hover uses the paragraph under the pointer, even on wrapped continuations.
  /// Never ask insertion hit testing to typeset a missing paragraph here.
  func paragraphStart(atY y: CGFloat) -> Int? {
    guard let layout = editor.textLayoutManager, let manager = layout.textContentManager else { return nil }
    let origin = editor.textContainerOrigin
    let point = NSPoint(x: editor.bounds.midX - origin.x, y: y - origin.y)
    guard let fragment = layout.textLayoutFragment(for: point), fragment.state == .layoutAvailable,
      point.y >= fragment.layoutFragmentFrame.minY - 1, point.y <= fragment.layoutFragmentFrame.maxY + 1
    else { return nil }
    return manager.offset(from: manager.documentRange.location, to: fragment.rangeInElement.location)
  }

  /// Keep the same logical anchor during scrolling. Mixed fonts and bidi
  /// segments can have different vertical centers on the same visual row.
  func selectionAnchor(at offset: Int?, in clip: NSRect) -> (offset: Int, rect: NSRect)? {
    let runs = selection(in: clip).text
    guard let anchor = offset ?? runs.first?.range.location,
      runs.contains(where: { NSLocationInRange(anchor, $0.range) }),
      let row = visualLine(at: anchor) else { return nil }
    let rect = runs.filter { NSIntersectionRange(row.range, $0.range).length > 0 }
      .reduce(NSRect.null) { $0.union($1.rect) }
    return rect.isEmpty ? nil : (anchor, rect)
  }

  /// Popovers follow the first native segment. Bound active layout to the
  /// start of the range even when the selection spans the entire document.
  func popoverAnchor(for range: NSRange) -> NSRect? {
    guard let storage = editor.textStorage, (0...storage.length).contains(range.location),
      (0...(storage.length - range.location)).contains(range.length),
      var rect = caretSelectionRect(for: NSRange(location: range.location, length: 0)),
      rect.height > 0 else { return nil }
    if range.length > 0, let row = visualLine(at: range.location),
      let layout = editor.textLayoutManager, let manager = layout.textContentManager,
      let start = manager.location(manager.documentRange.location, offsetBy: range.location),
      let end = manager.location(start, offsetBy: NSIntersectionRange(range, row.range).length),
      let query = NSTextRange(location: start, end: end) {
      let origin = editor.textContainerOrigin
      layout.enumerateTextSegments(in: query, type: .standard, options: .rangeNotRequired) { _, box, _, _ in
        guard !box.isEmpty else { return true }
        rect = box.offsetBy(dx: origin.x, dy: origin.y)
        return false
      }
    }
    rect.size.width = max(1, rect.width)
    return rect
  }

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

    var ascent: CGFloat { font.ascender }
    var descent: CGFloat { abs(font.descender) }
    var leading: CGFloat { font.leading }
    var capHeight: CGFloat { font.capHeight }
    var xHeight: CGFloat { font.xHeight }
    var capCenter: CGFloat { baseline - capHeight / 2 }
    var textCenter: CGFloat { baseline - (ascent - descent) / 2 }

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

  /// Logical source/paragraph line geometry derived from one measured TextKit layout pass.
  struct LogicalLineGeometry {
    let lineNumber: Int
    let range: NSRange
    let bounds: NSRect
    let baseline: CGFloat
  }

  /// Unified block layout descriptor shared by cards, gutters, placeholders,
  /// hover controls, selection overlays, and drag previews (Audit §6.5).
  struct BlockLayoutDescriptor {
    let nodeID: String
    let contentRange: NSRange
    let visualLines: [VisualLine]
    let logicalLines: [LogicalLineGeometry]
    let contentBounds: NSRect
    let outerBounds: NSRect
    let insertionBounds: NSRect
  }

  func blockLayoutDescriptor(
    for range: NSRange,
    nodeID: String,
    ensureLayout: Bool = false
  ) -> BlockLayoutDescriptor? {
    guard range.length > 0, let storage = editor.textStorage, NSMaxRange(range) <= storage.length,
      let layout = editor.textLayoutManager, let manager = layout.textContentManager,
      let startLoc = manager.location(manager.documentRange.location, offsetBy: range.location),
      let endLoc = manager.location(startLoc, offsetBy: range.length)
    else { return nil }

    let origin = editor.textContainerOrigin
    let base = editor.baseFont ?? editor.font ?? HaruDocumentTypography.bodyFont()
    let ns = storage.mutableString
    let limit = NSMaxRange(range)

    var visualLines: [VisualLine] = []
    var logicalLines: [LogicalLineGeometry] = []
    var contentBounds = NSRect.null
    var nextLogicalOffset = ns.lineRange(for: NSRange(location: range.location, length: 0)).location
    var lineNumber = 1

    layout.enumerateTextLayoutFragments(
      from: startLoc, options: ensureLayout ? [.ensuresLayout] : []
    ) { fragment in
      let fragRange = fragment.rangeInElement
      guard fragRange.location.compare(endLoc) == .orderedAscending else { return false }
      guard fragment.state == .layoutAvailable else { return true }
      let baseOffset = manager.offset(from: manager.documentRange.location, to: fragRange.location)
      let frame = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
      contentBounds = contentBounds.isNull ? frame : contentBounds.union(frame)

      for line in fragment.textLineFragments where line.characterRange.length > 0 {
        let offset = baseOffset + line.characterRange.location
        if offset >= limit { return false }
        let lineFont = (storage.attribute(.font, at: offset, effectiveRange: nil) as? NSFont) ?? base
        let vl = VisualLine(line, in: fragment, origin: origin, baseOffset: baseOffset, font: lineFont)
        visualLines.append(vl)
        if offset >= nextLogicalOffset {
          while nextLogicalOffset < offset && nextLogicalOffset < limit {
            let next = NSMaxRange(ns.lineRange(for: NSRange(location: nextLogicalOffset, length: 0)))
            guard next > nextLogicalOffset else { break }
            nextLogicalOffset = next
            lineNumber += 1
          }
          if offset == nextLogicalOffset {
            let logicalRange = ns.lineRange(for: NSRange(location: offset, length: 0))
            let clamped = NSIntersectionRange(logicalRange, range)
            logicalLines.append(LogicalLineGeometry(
              lineNumber: lineNumber, range: clamped, bounds: vl.bounds, baseline: vl.baseline))
            nextLogicalOffset = NSMaxRange(logicalRange)
            lineNumber += 1
          }
        }
      }
      return true
    }

    guard !contentBounds.isNull else { return nil }
    let outerBounds = editor.codeBlockCardRect(for: range, storage: storage, ensureLayout: ensureLayout) ?? contentBounds
    let insertionBounds = visualLines.first?.bounds ?? contentBounds
    return BlockLayoutDescriptor(
      nodeID: nodeID,
      contentRange: range,
      visualLines: visualLines,
      logicalLines: logicalLines,
      contentBounds: contentBounds,
      outerBounds: outerBounds,
      insertionBounds: insertionBounds
    )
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
