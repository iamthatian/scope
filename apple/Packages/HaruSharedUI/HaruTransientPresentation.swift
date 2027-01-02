import Foundation

/// Window- or scene-scoped coordinator for transient selection popovers.
/// Opening a peer selector closes the currently open peer in the same window
/// without interfering with other open windows or legitimate nested presentations.
@MainActor
final class HaruPresentationCoordinator {
  struct Peer: Equatable {
    let id: String
    let lifetime = UUID()
  }

  private struct Observer {
    let id: UUID
    let handler: @MainActor (Peer?) -> Void
  }

  private(set) var activePeer: Peer? {
    didSet {
      guard activePeer != oldValue else { return }
      let current = activePeer
      for observer in observers {
        observer.handler(current)
      }
    }
  }

  private var observers: [Observer] = []

  var activePeerID: String? { activePeer?.id }

  @discardableResult
  func open(peerID: String, allowNesting: Bool = false) -> Peer? {
    guard !allowNesting else { return nil }
    let peer = Peer(id: peerID)
    activePeer = peer
    return peer
  }

  func close(_ peer: Peer?) {
    if let peer, peer == activePeer { activePeer = nil }
  }

  func closeAll() { activePeer = nil }

  func isPeerActive(_ peerID: String) -> Bool {
    activePeerID == peerID
  }

  /// Observe peer transitions so native popovers dismiss when a sibling opens.
  /// Returns an opaque token that removes the observer when passed to `removeObserver(_:)`.
  @discardableResult
  func observe(_ handler: @escaping @MainActor (Peer?) -> Void) -> UUID {
    let id = UUID()
    observers.append(Observer(id: id, handler: handler))
    return id
  }

  func removeObserver(_ id: UUID) {
    observers.removeAll { $0.id == id }
  }
}
