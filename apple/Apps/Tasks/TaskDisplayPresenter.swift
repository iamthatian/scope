import AppKit
import Combine
import Observation

@MainActor final class TaskDisplayPresenter: NSObject, NSPopoverDelegate {
  enum DismissReason {
    case anchorToggle, competingPresentation, paneClosed, destinationChanged, anchorUnavailable, windowClosed, privacyLocked
  }

  private weak var model: TaskList?
  private(set) weak var anchor: NSView?
  private(set) var popover: NSPopover?
  private(set) var controller: TaskDisplayController?
  private let changed: () -> Void
  private var observers = Set<AnyCancellable>()
  private var tracking = false
  var isPresented: Bool { popover?.isShown == true }

  init(model: TaskList, changed: @escaping () -> Void) {
    self.model = model
    self.changed = changed
  }

  func toggle(from anchor: NSView) {
    if popover != nil { dismiss(.anchorToggle); return }
    guard let window = anchor.window, let model, !Privacy.shared.locked, !model.displayLayouts.isEmpty else { return }
    anchor.haruDismissTooltips()
    self.anchor = anchor
    let controller = TaskDisplayController { [weak self] action in
      guard let self, self.isPresented, !Privacy.shared.locked else { return }
      self.model?.applyDisplay(action)
      self.update()
    }
    self.controller = controller
    let pop = NSPopover()
    popover = pop
    pop.contentViewController = controller
    pop.behavior = .transient
    pop.delegate = self
    let center = NotificationCenter.default
    center.publisher(for: NSWindow.willCloseNotification, object: window)
      .sink { [weak self] _ in self?.dismiss(.windowClosed) }.store(in: &observers)
    Privacy.shared.$locked.filter { $0 }.sink { [weak self] _ in self?.dismiss(.privacyLocked) }.store(in: &observers)
    for name in [NSLocale.currentLocaleDidChangeNotification, NSUserDefaults.didChangeNotification,
                 NSWindow.didChangeScreenNotification] {
      center.publisher(for: name).receive(on: RunLoop.main).sink { [weak self] _ in
        self?.update(force: name == NSLocale.currentLocaleDidChangeNotification)
      }.store(in: &observers)
    }
    NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
      .sink { [weak self] _ in self?.update(force: true) }.store(in: &observers)
    update()
    controller.view.setFrameSize(pop.contentSize)
    pop.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    if !pop.isShown { clear() }
    changed()
  }

  // The pane's Combine subscription drives toolbar updates. Track nested
  // Observation reads separately and rearm after the model finishes writing.
  func update(force: Bool = false) {
    guard let popover, let controller, let model, let anchor else { return }
    guard !anchor.isHiddenOrHasHiddenAncestor, let window = anchor.window else {
      dismiss(.anchorUnavailable)
      return
    }
    let next: TaskDisplayConfiguration
    if tracking {
      next = TaskDisplayConfiguration(model)
    } else {
      tracking = true
      next = withObservationTracking {
        TaskDisplayConfiguration(model)
      } onChange: { [weak self, weak controller] in
        Task { @MainActor in
          guard let self, let controller, self.controller === controller else { return }
          self.tracking = false
          self.update()
        }
      }
    }
    guard !next.layouts.isEmpty else { dismiss(.destinationChanged); return }
    let motion = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    popover.animates = motion
    controller.apply(next, animated: motion && isPresented, force: force)
    let rect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
    let available = window.screen.map { max(rect.minY - $0.visibleFrame.minY, $0.visibleFrame.maxY - rect.maxY) - 40 } ?? 600
    let size = controller.measure(maxHeight: available)
    if popover.contentSize != size { popover.contentSize = size }
    if isPresented && popover.positioningRect != anchor.bounds { popover.positioningRect = anchor.bounds }
  }

  func dismiss(_ reason: DismissReason) {
    guard let popover else { return }
    if reason != .anchorToggle { popover.animates = false }
    popover.close()
    if self.popover === popover { clear() }
  }

  func popoverDidClose(_ notification: Notification) {
    if notification.object as? NSPopover === popover { clear() }
  }

  private func clear() {
    observers.removeAll()
    tracking = false
    popover?.delegate = nil
    popover?.contentViewController = nil
    popover = nil
    controller = nil
    anchor = nil
    changed()
  }
}
