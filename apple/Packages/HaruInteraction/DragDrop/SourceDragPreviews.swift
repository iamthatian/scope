#if os(macOS)
import AppKit

final class NativeStringDropView: NSView {
  var handler: SpatialStringDropDelegate
  override var isFlipped: Bool { true }

  init(handler: SpatialStringDropDelegate) {
    self.handler = handler
    super.init(frame: .zero)
    registerForDraggedTypes([.string, .URL, .fileURL])
  }
  required init?(coder: NSCoder) { nil }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    handler.onEntered(convert(sender.draggingLocation, from: nil))
    return draggingUpdated(sender)
  }

  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    switch handler.onUpdated(convert(sender.draggingLocation, from: nil)) {
    case .move: return .move
    case .copy: return .copy
    case .forbidden: return []
    }
  }

  override func draggingExited(_ sender: NSDraggingInfo?) { handler.onExited() }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    let values = sender.draggingPasteboard.pasteboardItems?.compactMap {
      $0.string(forType: .string) ?? $0.string(forType: .URL) ?? $0.string(forType: .fileURL)
    } ?? []
    return !values.isEmpty && handler.onPerform(values, convert(sender.draggingLocation, from: nil))
  }
}
#else
import UIKit

@MainActor final class NativeDragSource: NSObject, UIDragInteractionDelegate {
  var enabled: Bool
  var payload: () -> String
  var onBegin: () -> Void
  var onEnd: (Bool) -> Void
  var dragInteraction: UIDragInteraction?
  private var activeTokens: [ObjectIdentifier: UInt64] = [:]

  init(view: UIView, enabled: Bool = true, payload: @escaping () -> String,
    onBegin: @escaping () -> Void, onEnd: @escaping (Bool) -> Void) {
    self.enabled = enabled
    self.payload = payload
    self.onBegin = onBegin
    self.onEnd = onEnd
    super.init()
    let interaction = UIDragInteraction(delegate: self)
    interaction.isEnabled = enabled
    view.addInteraction(interaction)
    dragInteraction = interaction
  }

  #if TASKS
  func dragInteraction(_ interaction: UIDragInteraction, sessionDidMove session: UIDragSession) {
    if let window = interaction.view?.window {
      DragCard.shared.move(windowPoint: session.location(in: window))
    }
  }
  #endif

  func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
    guard enabled else { return [] }
    let text = payload()
    guard !text.isEmpty else { return [] }
    let coordinator = DragSessionCoordinator.shared
    onBegin()
    #if TASKS
    if let view = interaction.view {
      DragCard.shared.capture(view.bounds, in: view, at: session.location(in: view))
    }
    #endif
    let token = coordinator.session
    activeTokens[ObjectIdentifier(session)] = token
    coordinator.localPayload = text
    coordinator.beginDragging()
    let item = UIDragItem(itemProvider: NSItemProvider(object: text as NSString))
    item.localObject = text
    return [item]
  }

  func dragInteraction(_ interaction: UIDragInteraction,
    previewForLifting item: UIDragItem, session: UIDragSession) -> UITargetedDragPreview? {
    guard let view = interaction.view, view.window != nil,
      view.bounds.width > 1, view.bounds.height > 1 else { return nil }
    #if TASKS
    if DragCard.shared.isLifting {
      let proxy = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
      let config = UIDragPreviewParameters()
      config.backgroundColor = .clear
      config.shadowPath = UIBezierPath()
      return UITargetedDragPreview(view: proxy, parameters: config,
        target: UIDragPreviewTarget(container: view, center: session.location(in: view)))
    }
    #endif
    let parameters = UIDragPreviewParameters()
    parameters.backgroundColor = .clear
    parameters.visiblePath = UIBezierPath(
      roundedRect: view.bounds,
      cornerRadius: DragDropTuning.previewCornerRadius
    )
    return UITargetedDragPreview(view: view, parameters: parameters)
  }

  func dragInteraction(_ interaction: UIDragInteraction,
    sessionAllowsMoveOperation session: UIDragSession) -> Bool {
    true
  }

  #if TASKS
  func dragInteraction(_ interaction: UIDragInteraction,
    session: UIDragSession, willEndWith operation: UIDropOperation) {
    if DragCard.shared.isLifting && (operation == .cancel || operation == .forbidden) {
      endSession(session, committed: false)
    }
  }
  #endif

  func dragInteraction(_ interaction: UIDragInteraction,
    session: UIDragSession, didEndWith operation: UIDropOperation) {
    endSession(session, committed: operation != .cancel && operation != .forbidden)
  }

  private func endSession(_ session: UIDragSession, committed: Bool) {
    let key = ObjectIdentifier(session)
    guard let token = activeTokens.removeValue(forKey: key) else { return }
    let coordinator = DragSessionCoordinator.shared
    #if TASKS
    DragCard.shared.endSession(token, committed: committed)
    #endif
    guard coordinator.session == token else { return }
    coordinator.localPayload = nil
    onEnd(committed)
  }
}

#endif
