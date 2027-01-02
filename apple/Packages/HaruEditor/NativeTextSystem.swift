import AppKit

/// NSTextView does not retain the full stack when given a custom text container.
@MainActor final class NativeTextSystem {
  let content = NSTextContentStorage()
  let layout = HaruTextLayoutManager()
  let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))

  static func makeEditor() -> ListTextView {
    let system = NativeTextSystem()
    system.content.addTextLayoutManager(system.layout)
    system.layout.textContainer = system.container
    let editor = ListTextView(frame: .zero, textContainer: system.container)
    system.container.widthTracksTextView = true
    system.layout.editor = editor
    editor.nativeTextSystem = system
    return editor
  }
}

/// AppKit composites a cached selection independently of selectedTextAttributes.
/// Only suppress the live rich selection fill request. Other callers, including
/// insertion points, hit testing and the IME, still receive native segments.
final class HaruTextLayoutManager: NSTextLayoutManager {
  weak var editor: ListTextView?
  var queryingNativeGeometry = false

  override func enumerateTextSegments(in range: NSTextRange, type: SegmentType, options: SegmentOptions,
    using block: (NSTextRange?, CGRect, CGFloat, NSTextContainer) -> Bool) {
    if type == .selection, !range.isEmpty, options == .rangeNotRequired,
      !queryingNativeGeometry, Thread.isMainThread, let content = textContentManager,
      let editor, MainActor.assumeIsolated({
        guard editor.richEditing, !editor.sourceMode, !editor.hasMarkedText() else { return false }
        let start = content.offset(from: content.documentRange.location, to: range.location)
        let length = content.offset(from: range.location, to: range.endLocation)
        return editor.selectedRanges.contains { $0.rangeValue == NSRange(location: start, length: length) }
      }) { return }
    super.enumerateTextSegments(in: range, type: type, options: options, using: block)
  }
}
