import AppIntents
import Foundation

struct OpenCaptureIntent: AppIntent {
  static var title: LocalizedStringResource = "Open Quick Capture"
  static var openAppWhenRun: Bool = true
  static let opened = Notification.Name("HaruCaptureRequested")
  static let flag = "HaruCaptureRequested"
  @MainActor func perform() async throws -> some IntentResult {
    UserDefaults.standard.set(true, forKey: Self.flag)
    NotificationCenter.default.post(name: Self.opened, object: nil)
    return .result()
  }
}

#if os(iOS)
import ActivityKit
struct HaruFocusAttributes: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    let boundaries: [Date]
  }
  let taskID: UUID
  let started: Date
}
#endif
