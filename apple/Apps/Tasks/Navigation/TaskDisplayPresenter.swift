import AppKit
import Combine
import Observation
import os

enum DisplayTiming {
  private static let log = OSSignposter(subsystem: "Haru.Tasks", category: "Display")
  static func measure<T>(_ name: StaticString, _ work: () -> T) -> T {
    let state = log.beginInterval(name)
    defer { log.endInterval(name, state) }
    return work()
  }
}

@MainActor final class TaskDisplayPresenter {
  enum DismissReason {
    case escape, anchorToggle, competingPresentation, paneClosed, destinationChanged, anchorUnavailable, windowClosed, privacyLocked
  }

  private weak var model: TaskList?
  private(set) weak var anchor: NSView?
  private(set) var popover: HaruMenuPanel?
  private(set) var controller: TaskDisplayController?
  private let changed: () -> Void
  private var observers = Set<AnyCancellable>()
  private var tracking = false
  var isPresented: Bool { popover?.isVisible == true }

  init(model: TaskList, changed: @escaping () -> Void) {
    self.model = model
    self.changed = changed
  }

  func toggle(from anchor: NSView) {
    if popover != nil { dismiss(.anchorToggle); return }
    guard anchor.window != nil, let model, !Privacy.shared.locked, !model.displayLayouts.isEmpty else { return }
    anchor.haruDismissTooltips()
    self.anchor = anchor
    let controller = TaskDisplayController { [weak self] action in
      guard let self, self.isPresented, !Privacy.shared.locked else { return }
      self.model?.applyDisplay(action)
      self.update()
    }
    controller.onEscape = { [weak self] in self?.dismiss(.escape) }
    self.controller = controller
    let pop = HaruMenuPanel(controller: controller)
    popover = pop
    pop.didClose = { [weak self] in self?.clear() }
    let center = NotificationCenter.default
    Privacy.shared.$locked.filter { $0 }.sink { [weak self] _ in self?.dismiss(.privacyLocked) }.store(in: &observers)
    for name in [NSLocale.currentLocaleDidChangeNotification, UserDefaults.didChangeNotification,
                 NSWindow.didChangeScreenNotification] {
      center.publisher(for: name).receive(on: RunLoop.main).sink { [weak self] _ in
        self?.update(force: name == NSLocale.currentLocaleDidChangeNotification)
      }.store(in: &observers)
    }
    NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
      .sink { [weak self] _ in self?.update(force: true) }.store(in: &observers)
    update()
    guard self.popover === pop, pop.isVisible else { clear(); return }
    controller.focusLayout()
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
    DisplayTiming.measure("Reconcile settings") {
      controller.apply(next, animated: motion && isPresented, force: force)
    }
    let rect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
    let available = window.screen.map {
      max(rect.minY - $0.visibleFrame.minY, $0.visibleFrame.maxY - rect.maxY) - HaruMetrics.Menu.padding * 4
    } ?? 600
    let size = DisplayTiming.measure("Measure popover") { controller.measure(maxHeight: available) }
    DisplayTiming.measure("Resize menu") {
      if popover.anchor != nil { popover.position(size: size, animated: motion) }
      else { popover.show(from: anchor, size: size) }
    }
  }

  func dismiss(_ reason: DismissReason) {
    guard let popover else { return }
    popover.close()
    // A panel that never acquired a parent cannot fire didClose.
    if self.popover === popover { clear() }
  }

  private func clear() {
    observers.removeAll()
    tracking = false
    popover?.contentViewController = nil
    popover = nil
    controller = nil
    anchor = nil
    changed()
  }
}
