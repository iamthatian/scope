import Foundation
import UserNotifications

// Compile only with the production TaskReminders adapter. Keep requests and
// triggers native, substituting the delivery service so no system alerts fire.
@MainActor final class UNUserNotificationCenter {
  private static let instance = UNUserNotificationCenter()
  static func current() -> UNUserNotificationCenter { instance }
  var authorized = false
  var attempts = 0
  var requests: [UNNotificationRequest] = []
  var actions = Set<String>()
  func deliveredNotifications() async -> [UNNotification] { [] }
  func removeDeliveredNotifications(withIdentifiers ids: [String]) {}
  func pendingNotificationRequests() async -> [UNNotificationRequest] { requests }
  func removePendingNotificationRequests(withIdentifiers ids: [String]) {
    requests.removeAll { ids.contains($0.identifier) }
  }
  func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {
    actions = Set(categories.flatMap { $0.actions.map(\.identifier) })
  }
  func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
    precondition(options.contains(.alert))
    attempts += 1
    return authorized
  }
  func add(_ request: UNNotificationRequest) async throws {
    requests.removeAll { $0.identifier == request.identifier }
    requests.append(request)
  }
}

// Companion types used by the platform adapter outside the app target.
struct TaskList {
  func handleReminder(_ action: String, key: String, revision: Int?) { fatalError("Unexpected response") }
}
struct FocusPhase: Equatable {
  let start, end: Date
  let work: Bool
  let round: Int
}
struct PlaceAlert: Equatable {}

@main struct Check {
  @MainActor static func main() async throws {
    let adapter = TaskReminders()
    let center = UNUserNotificationCenter.current()
    let task = UUID()
    let time = Date(timeIntervalSinceReferenceDate: Date().timeIntervalSinceReferenceDate.rounded(.up) + 3600)
    let dates = [task: [Date.distantPast, time]]
    let revisions = [task.uuidString: 4]
    var messages = [String]()
    func report(_ s: String) { messages.append(s) }
    func waitFor(_ condition: () -> Bool) async throws {
      for _ in 0..<250 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(20))
      }
      preconditionFailure("Timed out waiting for reminder adapter")
    }
    adapter.reconcile(dates, places: [:], revisions: revisions, report: report)
    try await waitFor { !messages.isEmpty }
    precondition(messages[0].contains("Allow notifications") && center.requests.isEmpty)
    center.authorized = true
    adapter.reconcile(dates, places: [:], revisions: revisions, report: report)
    try await waitFor { center.requests.count == 1 }
    let request = center.requests[0]
    precondition(request.content.userInfo["task"] as? String == task.uuidString)
    precondition(request.content.userInfo["revision"] as? Int == 4)
    precondition(center.actions == ["complete", "snooze", "reschedule"])
    let trigger = request.trigger as! UNCalendarNotificationTrigger
    precondition(!trigger.repeats && trigger.nextTriggerDate() == time)
    let many = (1...70).map { time.addingTimeInterval(Double($0 * 60)) }
    let focus = FocusPhase(start: time, end: time.addingTimeInterval(30), work: true, round: 1)
    adapter.reconcile([task: many.reversed()], phases: [task: [focus]], places: [:],
                      revisions: revisions, report: report)
    try await waitFor { center.requests.count == 64 && messages.count == 2 }
    let fires = center.requests.map { ($0.trigger as! UNCalendarNotificationTrigger).nextTriggerDate()! }
    precondition(fires == [focus.end] + Array(many.prefix(63)))
    precondition(center.requests.first?.content.title == "Haru Focus")
    let unrelated = UNNotificationRequest(identifier: "unrelated", content: UNMutableNotificationContent(), trigger: nil)
    try await center.add(unrelated)
    adapter.reconcile(dates, places: [:], revisions: revisions, report: report)
    adapter.reconcile([:], places: [:], revisions: [:], report: report)
    try await waitFor { center.requests.map(\.identifier) == ["unrelated"] }
    precondition(center.attempts == 3)
    print("PASS reminder adapter denial, retry, revision, actions, calendar triggers, focus, limit and cancellation")
  }
}
