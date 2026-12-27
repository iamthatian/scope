#if TASKS
  import WatchConnectivity
  import UIKit

  final class WatchCompanion: NSObject, WCSessionDelegate {
    @MainActor static let shared = WatchCompanion()
    @MainActor weak var model: TaskList?
    @MainActor func start(_ model: TaskList) {
      guard WCSession.isSupported(), Storage.benchmarkRoot == nil,
        ProcessInfo.processInfo.environment["HARU_TEST_DIR"] == nil
      else { return }
      self.model = model
      WCSession.default.delegate = self
      WCSession.default.activate()
    }
    func session(
      _ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?
    ) {}
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    func session(
      _ session: WCSession, didReceiveMessage message: [String: Any],
      replyHandler: @escaping ([String: Any]) -> Void
    ) {
      Task { @MainActor in
        guard let w = self.model, w.ready, !w.hasDrafts, !Privacy.shared.locked,
          UIApplication.shared.applicationState == .active
        else {
          replyHandler(["error": "Open and unlock Tasks on iPhone."])
          return
        }
        do {
          w.reload()
          switch message["action"] as? String {
          case "complete":
            guard let key = message["id"] as? String, let id = UUID(uuidString: key),
              let row = w.item(id), row.revision == message["revision"] as? Int,
              !row.trashed, row.completed == nil, row.canceled == nil, w.change([row], "toggle")
            else {
              replyHandler(["error": "Task changed. Refresh first."])
              return
            }
          case "add":
            guard let title = message["title"] as? String,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              title.utf8.count <= 4096
            else {
              replyHandler(["error": "Enter a short task."])
              return
            }
            _ = try CaptureDraft(body: title, destination: .tasks, parse: true).commit(
              .tasks, catalog: w.catalog, as: Todo.self)
            w.reload()
          case "list": break
          default:
            replyHandler(["error": "Unsupported request."])
            return
          }
          struct Item: Encodable {
            let id: UUID
            let title: String
            let revision: Int
          }
          let rows = w.items.lazy.filter {
            !$0.trashed && $0.completed == nil && $0.canceled == nil
          }
          .prefix(20).map {
            Item(id: $0.id, title: String($0.name.prefix(100)), revision: $0.revision)
          }
          replyHandler(["rows": try JSONEncoder().encode(Array(rows))])
        } catch { replyHandler(["error": "Check Tasks on iPhone."]) }
      }
    }
  }
#endif
