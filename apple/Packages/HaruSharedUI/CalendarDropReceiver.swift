#if TASKS
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
typealias MarkerView = NSView
#else
import UIKit
typealias MarkerView = UIView
#endif

enum CalendarTransfer {
  // Accept Haru task references (including multi-line exports) or one habit.
  // An external string cannot select a saved view or simulate a local event.
  static func references(_ values: [String]) -> [String] {
    let lines = values.flatMap { $0.split(whereSeparator: \.isNewline) }
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    if lines.count == 1, lines[0].hasPrefix("haru-habit|") { return lines }
    var seen = Set<UUID>()
    return lines.filter { line in
      guard let id = EntityRef.taskID(line) else { return false }
      return seen.insert(id).inserted
    }
  }

  #if os(macOS)
  static func read(_ board: NSPasteboard) -> [String] {
    references((board.pasteboardItems ?? []).compactMap { item in
      if let url = item.string(forType: .URL), EntityRef.taskID(url) != nil { return url }
      return item.string(forType: .string)
    })
  }
  #endif
}

// Mark native drop rectangles without intercepting taps or wheel gestures.
@MainActor final class Regions {
  static let shared = Regions()
  let markers = NSHashTable<MarkerView>.weakObjects()
  weak var current: MarkerView?
  var active: SpatialStringDropDelegate?
  weak var savedMove: SavedMove?
  var savedID: String? { savedMove?.source }
  var dueID: UUID?
  var dragIDs: Set<String> {
    if let savedID { return [savedID] }
    if let dueID { return [dueID.uuidString] }
    return Set(DragSessionCoordinator.shared.activeTaskIDs.map(\.uuidString))
  }
  let landings = NSHashTable<MarkerView>.weakObjects()

  func landing(in root: MarkerView) -> CGRect? {
    guard let current else { return nil }
    let slot = current.convert(current.bounds, to: root)
    let rects = landings.allObjects.compactMap { view -> CGRect? in
      guard view.isDescendant(of: root), view.window === root.window else { return nil }
      let rect = view.convert(view.bounds, to: root)
      return slot.contains(CGPoint(x: rect.midX, y: rect.midY)) ? rect : nil
    }
    return rects.min { $0.minY < $1.minY }
  }

  // Exiting clears only the proposal. The source owns the drag until release.
  func leave() {
    let previous = active
    current = nil
    active = nil
    DragCard.shared.inHours = false
    previous?.onExited()
  }

  var localPayload: String? { savedID ?? DragSessionCoordinator.shared.localPayload }

  func track(_ point: CGPoint, in root: MarkerView, commit: Bool = false,
             external: [String] = [], nativeLanding: ((CGRect) -> Void)? = nil) -> Bool {
    guard let marker = markers.allObjects.compactMap({ $0 as? Region.Marker }).first(where: {
            guard $0.savedMove === savedMove, $0.dueOnly == (dueID != nil), $0.window === root.window, $0.isDescendant(of: root) else { return false }
            let local = $0.convert(point, from: root)
            #if os(macOS)
            return $0.bounds.contains(local) && !$0.isHiddenOrHasHiddenAncestor && $0.visibleRect.contains(local)
            #else
            var view: UIView? = $0
            while let v = view {
              if v.isHidden || (v.clipsToBounds && !v.bounds.contains(v.convert(point, from: root))) { return false }
              view = v.superview
            }
            return $0.bounds.contains(local)
            #endif
          }), let handler = marker.handler else { leave(); return false }
    let location = marker.convert(point, from: root)
    if marker !== current {
      leave()
      current = marker
      handler.onEntered(location)
    }
    active = handler
    guard handler.onUpdated(location) != .forbidden else { leave(); return false }
    if commit {
      guard let payload = localPayload else {
        leave()
        let values = CalendarTransfer.references(external)
        return !values.isEmpty && handler.onPerform(values, location)
      }
      let card = DragCard.shared
      let slot = landing(in: root)
      let target = card.canvas.flatMap { canvas -> CGRect? in
        guard card.isLifting, let rect = slot else { return nil }
        #if os(macOS)
        guard let source = canvas.window, let destination = root.window else { return nil }
        if source === destination { return root.convert(rect, to: canvas) }
        let screen = destination.convertToScreen(root.convert(rect, to: nil))
        return canvas.convert(source.convertFromScreen(screen), from: nil)
        #else
        return root.convert(rect, to: canvas)
        #endif
      }
      let ids = dragIDs
      let accepted = handler.onPerform([payload], location)
      if accepted, let slot, target == nil { nativeLanding?(slot) }
      if accepted, let target { card.settle(at: target, ids: ids) }
      if card.isLifting { card.end(committed: accepted) }
      leave()
      return accepted
    }
    return true
  }
}

struct Region {
  let handler: SpatialStringDropDelegate
  var savedMove: SavedMove?
  var dueOnly = false
  final class Marker: MarkerView {
    var savedMove: SavedMove?
    var dueOnly = false
    var handler: SpatialStringDropDelegate?
    #if os(macOS)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    #endif
  }
  @MainActor func make() -> Marker {
    let marker = Marker()
    marker.handler = handler
    #if os(iOS)
      marker.isUserInteractionEnabled = false
    #endif
    marker.dueOnly = dueOnly
    marker.savedMove = savedMove
    Regions.shared.markers.add(marker)
    return marker
  }
}

#if os(macOS)
final class CalendarDragSurface: NSView {
    override var isFlipped: Bool { true }
    override init(frame: CGRect) {
      super.init(frame: frame)
      registerForDraggedTypes([.string, .URL])
    }
    required init?(coder: NSCoder) { nil }
    override func wantsPeriodicDraggingUpdates() -> Bool { true }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
      if Regions.shared.localPayload == nil && CalendarTransfer.read(sender.draggingPasteboard).isEmpty {
        Regions.shared.leave()
        return []
      }
      let point = convert(sender.draggingLocation, from: nil)
      if let scroll = hitTest(convert(point, to: superview))?.enclosingScrollView,
         scroll.isDescendant(of: self) {
        scroll.dragAutoscroll(for: sender.draggingLocation)
      }
      let valid = Regions.shared.track(point, in: self)
      if let window { DragCard.shared.move(screen: window.convertPoint(toScreen: sender.draggingLocation)) }
      guard valid else { return [] }
      return Regions.shared.localPayload == nil ? .copy : .move
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { Regions.shared.leave() }
    override func draggingEnded(_ sender: NSDraggingInfo) { Regions.shared.leave() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      let regions = Regions.shared
      let point = convert(sender.draggingLocation, from: nil)
      if regions.localPayload != nil {
        // Native list and board drags bring an AppKit image, not a calendar
        // card. Freeze its destination before the write rebuilds the rows.
        var target: CGRect?
        let native = !DragCard.shared.isLifting
        let accepted = regions.track(point, in: self, commit: true) { target = $0 }
        if native, accepted, let target, let window {
          settleDraggingItems(sender, toScreen: window.convertToScreen(convert(target, to: nil)))
        }
        return accepted
      }
      let strings = CalendarTransfer.read(sender.draggingPasteboard)
      return regions.track(point, in: self, commit: true, external: strings)
    }
  }
#else
final class CalendarDragSurface: UIView {
  private let receiver = Delegate()
  override init(frame: CGRect) {
    super.init(frame: frame)
    addInteraction(UIDropInteraction(delegate: receiver))
  }
  required init?(coder: NSCoder) { nil }
  final class Delegate: NSObject, UIDropInteractionDelegate {
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
      session.canLoadObjects(ofClass: NSString.self) || session.canLoadObjects(ofClass: NSURL.self)
    }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
      guard let view = interaction.view else { return UIDropProposal(operation: .cancel) }
      let valid = Regions.shared.track(session.location(in: view), in: view)
      if let window = view.window { DragCard.shared.move(windowPoint: session.location(in: window)) }
      guard valid else { return UIDropProposal(operation: .cancel) }
      return UIDropProposal(operation: Regions.shared.localPayload == nil ? .copy : .move)
    }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) { Regions.shared.leave() }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) { Regions.shared.leave() }
    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
      guard let view = interaction.view else { return }
      let regions = Regions.shared
      let point = session.location(in: view)
      if regions.localPayload != nil {
        _ = regions.track(point, in: view, commit: true)
      } else if regions.track(point, in: view), let marker = regions.current, let handler = regions.active {
        // Capture the actual release target before UIKit ends the session.
        let location = marker.convert(point, from: view)
        regions.leave()
        let token = DragSessionCoordinator.shared.session
        SpatialStringDropDelegate.load(session.items.map(\.itemProvider), preferURLs: true) { loaded in
          let values = CalendarTransfer.references(loaded)
          guard !values.isEmpty, token == DragSessionCoordinator.shared.session else { return }
          _ = handler.onPerform(values, location)
        }
      }
    }
  }
}
#endif
#endif
