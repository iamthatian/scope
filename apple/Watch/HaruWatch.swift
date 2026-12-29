import SwiftUI
import WatchConnectivity

struct WatchTask: Identifiable, Codable {
  let id: UUID
  let title: String
  let revision: Int
}
@MainActor final class PhoneConnection: NSObject, ObservableObject, WCSessionDelegate {
  @Published var rows = [WatchTask]()
  @Published var text = ""
  @Published var error: String?
  @Published var busy = false
  override init() {
    super.init()
    WCSession.default.delegate = self
    WCSession.default.activate()
  }
  nonisolated func session(
    _ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?
  ) {
    Task { @MainActor in self.send() }
  }
  nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
    Task { @MainActor in self.send() }
  }
  func send(_ action: String = "list", row: WatchTask? = nil) {
    guard !busy else { return }
    guard WCSession.default.activationState == .activated, WCSession.default.isReachable else {
      error = String(localized: "Open Haru Tasks on iPhone.")
      rows = []
      return
    }
    busy = true
    var message: [String: Any] = ["action": action]
    if let row {
      message["id"] = row.id.uuidString
      message["revision"] = row.revision
    }
    if action == "add" { message["title"] = text }
    WCSession.default.sendMessage(
      message,
      replyHandler: { reply in
        let issue = reply["error"] as? String
        let data = reply["rows"] as? Data ?? Data()
        Task { @MainActor in
          self.busy = false
          self.rows = (try? JSONDecoder().decode([WatchTask].self, from: data)) ?? []
          self.error = issue
          if issue == nil && action == "add" { self.text = "" }
        }
      },
      errorHandler: { _ in
        Task { @MainActor in
          self.busy = false
          self.rows = []
          self.error = String(localized: "Connection lost. Refresh before retrying.")
        }
      })
  }
}
@main struct HaruWatch: App {
  @StateObject private var phone = PhoneConnection()
  @Environment(\.scenePhase) private var phase
  var body: some Scene {
    WindowGroup {
      NavigationStack {
        List {
          TextField("New task", text: $phone.text)
          if !phone.text.isEmpty { Button("Add to Inbox") { phone.send("add") } }
          if let error = phone.error { Text(error).font(.caption) }
          Button("Refresh") { phone.send() }
          Section("Open tasks") {
            ForEach(phone.rows) { row in
              Button {
                phone.send("complete", row: row)
              } label: {
                Label(row.title, systemImage: "circle")
              }
            }
          }
        }.disabled(phone.busy).navigationTitle("Haru Tasks")
      }.onChange(of: phase) {
        if phase == .active { phone.send() } else { phone.rows = [] }
      }.privacySensitive()
    }
  }
}
