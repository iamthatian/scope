import AppKit

struct SelectionGeometry {
  struct Run {
    let range: NSRange
    let rect: NSRect
  }
  struct Key: Equatable {
    let generation, layoutRevision: UInt64
    let clip: NSRect
    let origin: NSPoint
    let width: CGFloat
    let viewport: NSRange?
  }
  var text: [Run] = []
  var breaks: [NSRect] = []
  var objects: [Int: NSRect] = [:]
  var visibleBounds: NSRect {
    (text.map(\.rect) + breaks + objects.values).reduce(NSRect.null) { $0.union($1) }
  }

  @MainActor func paint(active: Bool) {
    let color = active ? NSColor.selectedTextBackgroundColor : NSColor.unemphasizedSelectedTextBackgroundColor
    color.withAlphaComponent(0.68).setFill()
    let path = NSBezierPath()
    for run in text { path.append(NSBezierPath(rect: run.rect)) }
    for rect in breaks { path.append(NSBezierPath(rect: rect)) }
    path.fill()
  }
}

extension EditorGeometry {
  /// Restrict native segment enumeration to laid-out viewport fragments.
  /// Never ensure layout for a selection, even when selecting the entire file.
  func selection(in clip: NSRect) -> SelectionGeometry {
    var result = SelectionGeometry()
    guard !clip.isEmpty, let storage = editor.textStorage,
      let layout = editor.textLayoutManager, let content = layout.textContentManager else { return result }
    let ranges = editor.selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
    guard !ranges.isEmpty else { return result }
    let origin = editor.textContainerOrigin
    let start = content.documentRange.location
    let viewport = layout.textViewportLayoutController.viewportRange
    let coordinator = editor.selectionCoordinator
    let key = SelectionGeometry.Key(generation: coordinator.generation, layoutRevision: editor.layoutRevision,
      clip: clip, origin: origin, width: editor.bounds.width, viewport: viewport.map {
        NSRange(location: content.offset(from: start, to: $0.location),
          length: content.offset(from: $0.location, to: $0.endLocation))
      })
    if let cache = coordinator.geometry, cache.0 == key { return cache.1 }
    layout.enumerateTextLayoutFragments(from: viewport?.location, options: []) { fragment in
      if let viewport, fragment.rangeInElement.location.compare(viewport.endLocation) != .orderedAscending { return false }
      guard fragment.state == .layoutAvailable else { return true }
      let frame = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
      if frame.minY > clip.maxY { return false }
      guard frame.maxY >= clip.minY else { return true }
      let native = fragment.rangeInElement
      let span = NSRange(location: content.offset(from: start, to: native.location),
        length: content.offset(from: native.location, to: native.endLocation))
      for range in ranges {
        let hit = NSIntersectionRange(span, range)
        guard hit.length > 0 else { continue }
        SelectionCapabilities.enumerate(hit, in: storage) { kind, part in
          guard let a = content.location(start, offsetBy: part.location),
            let b = content.location(a, offsetBy: kind == .lineBreak ? 0 : part.length),
            let query = NSTextRange(location: a, end: b) else { return }
          layout.enumerateTextSegments(in: query, type: kind == .lineBreak ? .selection : .standard,
            options: []) { segment, box, _, _ in
            var rect = box.offsetBy(dx: origin.x, dy: origin.y)
            if kind == .lineBreak { rect.size.width = 3 }
            if kind == .object, let attachment = storage.attribute(.attachment, at: part.location,
              effectiveRange: nil) as? NSTextAttachment, let frames = attachmentFrames(for: attachment) {
              rect = frames.content
            }
            rect = rect.intersection(clip)
            guard !rect.isEmpty else { return true }
            switch kind {
            case .lineBreak: result.breaks.append(rect)
            case .object: result.objects[part.location] = rect
            case .text, .code:
              let run = segment.map { NSRange(location: content.offset(from: start, to: $0.location),
                length: content.offset(from: $0.location, to: $0.endLocation)) } ?? part
              result.text.append(.init(range: run, rect: rect))
            }
            return true
          }
        }
      }
      return true
    }
    if key.generation == coordinator.generation, key.layoutRevision == editor.layoutRevision,
      !result.text.isEmpty || !result.breaks.isEmpty {
      coordinator.geometry = (key, result)
    }
    return result
  }
}
