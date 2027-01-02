import AppKit

@MainActor final class TaskFocusPresentation: NSObject, NSPopoverDelegate {
  private let popup = NSPopover()
  private let popoverHandle = WindowPopoverHandle(peerID: "focusControl")
  private let close: () -> Void
  private let request: TaskList.FocusPresentationRequest?
  private weak var w: TaskList?
  init(_ w: TaskList, in pane: NSView, close: @escaping () -> Void) {
    self.w = w
    self.request = w.focusRequest
    self.close = close
    super.init()
    let controller = TaskFocusView(w: w, target: w.requestedFocusTask)
    controller.closeAction = { [weak self] in self?.popup.performClose(nil) }
    popup.contentViewController = controller
    popup.contentSize = CGSize(width: 320, height: 410)
    popup.behavior = .transient
    popup.delegate = self
    DispatchQueue.main.async { [weak self, weak pane] in
      guard let self, let pane, let window = pane.window else { return }
      self.popoverHandle.track(self.popup, in: window)
      let anchor = w.requestedFocusTask.flatMap { w.taskWindow?.focusAnchor(for: $0, in: w) }
      let rect = CGRect(x: anchor?.x ?? pane.bounds.midX, y: (anchor?.y ?? pane.bounds.midY) + 44, width: 2, height: 2)
      self.popup.show(relativeTo: rect, of: pane, preferredEdge: .maxX)
    }
  }
  func popoverDidClose(_ notification: Notification) {
    popoverHandle.release()
    if let request, w?.focusRequest == request {
      w?.focusRequest = nil
    }
    close()
  }
}
