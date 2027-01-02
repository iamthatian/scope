#if os(macOS)
  import AppKit

  /// Transparent region that displays a horizontal resize cursor when permitted by `InteractionContext`.
  @MainActor final class HorizontalResizeCursor: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func resetCursorRects() {
      if window?.interaction.permits(.cursor, self) == true {
        addCursorRect(bounds, cursor: .resizeLeftRight)
      }
    }
  }
#endif
