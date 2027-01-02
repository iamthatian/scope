#if os(macOS)
import AppKit

/// Only an empty piece of chrome may begin a window drag. Enabling background
/// dragging for the entire window would take gestures away from the workspace.
class WindowDragArea: NSView {
  override var mouseDownCanMoveWindow: Bool { true }

  override func mouseDown(with event: NSEvent) {
    guard let window, window.isMovable else { return super.mouseDown(with: event) }
    guard event.clickCount == 2 else {
      window.performDrag(with: event)
      return
    }
    guard !window.styleMask.contains(.fullScreen) else { return }
    switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")?.lowercased() {
    case "minimize": window.performMiniaturize(nil)
    case "none": break
    default: window.performZoom(nil)
    }
  }
}
#endif
