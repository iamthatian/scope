#if os(macOS)
import AppKit

/// The clip view is sampled only when navigation saves a checkpoint. Restore
/// an explicit history offset before considering a keyboard selection reveal.
@MainActor final class LibraryViewport {
  private var visit: Int?
  private var revision: Int?
  private var selected: UUID?
  private var restore: CGFloat?
  private var reveal: UUID?

  func update(_ w: AppModel, scroll: NSScrollView) {
    w.readListOffset = { [weak scroll] in
      guard let scroll, scroll.window != nil else { return nil }
      return scroll.contentView.bounds.minY + scroll.contentInsets.top
    }
    if visit != w.visitNumber || revision != w.viewportRevision {
      restore = w.restoredOffset
      reveal = restore == nil && w.kind == .journal ? w.selected : nil
    } else if selected != w.selected && w.restoredOffset == nil {
      reveal = w.selected
    }
    visit = w.visitNumber
    revision = w.viewportRevision
    selected = w.selected
  }

  func apply(_ document: NSView, rect: (UUID) -> CGRect?) {
    guard document.visibleRect.height > 0 else { return }
    if let restore {
      document.scroll(NSPoint(x: 0, y: max(0, min(restore, document.bounds.height - document.visibleRect.height))))
    } else if let reveal, let frame = rect(reveal) {
      document.scrollToVisible(frame)
    }
    restore = nil
    reveal = nil
  }
}
#endif
