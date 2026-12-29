import AppIntents
import SwiftUI

struct SaveCaptureIntent: AppIntent {
  static var title: LocalizedStringResource = "Save a capture draft"
  static var description = IntentDescription(
    "Save text on this device for review in Quick Capture.")
  static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
  @Parameter(title: "Text") var text: String
  func perform() async throws -> some IntentResult {
    #if JOURNAL
      let kind = Kind.journal
    #elseif TASKS
      let kind = Kind.tasks
    #else
      let kind = Kind.notes
    #endif
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      text.utf8.count <= 1_048_576
    else { throw CocoaError(.fileWriteInvalidFileName) }
    _ = try CaptureQueue(kind: kind, name: "editing").save(
      CaptureDraft(body: text, destination: kind))
    return .result()
  }
}
struct CaptureShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    #if TASKS
      AppShortcut(intent: SetHabitMeasurement(), phrases: ["Log a habit in \(.applicationName)"],
                  shortTitle: "Set Habit Amount", systemImageName: "repeat.circle")
      AppShortcut(intent: AddHaruTask(), phrases: ["Add a task in \(.applicationName)"],
                  shortTitle: "Add Task", systemImageName: "checkmark.circle")
      AppShortcut(intent: EmailToTask(), phrases: ["Create a task from email in \(.applicationName)"],
                  shortTitle: "Email to Task", systemImageName: "envelope")
    #endif
    AppShortcut(
      intent: OpenCaptureIntent(), phrases: ["Capture in \(.applicationName)"],
      shortTitle: "Quick Capture", systemImageName: "square.and.pencil")
    AppShortcut(
      intent: SaveCaptureIntent(), phrases: ["Save a draft in \(.applicationName)"],
      shortTitle: "Save Draft", systemImageName: "tray")
  }
}
extension View {
  func captureShortcuts<R: Entity>(_ w: Library<R>) -> some View {
    func consume() {
      guard !Privacy.shared.locked, UserDefaults.standard.bool(forKey: OpenCaptureIntent.flag)
      else { return }
      UserDefaults.standard.removeObject(forKey: OpenCaptureIntent.flag)
      w.exchanging = true
    }
    return onAppear { consume() }.onReceive(
      NotificationCenter.default.publisher(for: OpenCaptureIntent.opened)
    ) { _ in consume() }
  }
}

#if TASKS
private enum IntentIssue: LocalizedError {
  case unlock, invalid
  var errorDescription: String? {
    switch self {
    case .unlock: "Open and unlock Haru Tasks first."
    case .invalid: "Enter a task title."
    }
  }
}
struct AddHaruTask: AppIntent {
  static var title: LocalizedStringResource = "Add Task"
  static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
  static var openAppWhenRun: Bool = true
  @Parameter(title: "Task") var text: String
  @MainActor func perform() throws -> some IntentResult {
    guard !Privacy.shared.locked else { throw IntentIssue.unlock }
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw IntentIssue.invalid }
    _ = try CaptureDraft(body:text, destination:.tasks, parse:true).commit(.tasks, as: Todo.self)
    return .result()
  }
}
struct EmailToTask: AppIntent {
  static var title: LocalizedStringResource = "Create Task from Email"
  static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
  static var openAppWhenRun: Bool = true
  @Parameter(title: "Subject") var subject: String
  @Parameter(title: "Message") var message: String
  @MainActor func perform() throws -> some IntentResult {
    guard !Privacy.shared.locked else { throw IntentIssue.unlock }
    guard !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw IntentIssue.invalid }
    _ = try TaskAccess.create([Todo(title:subject,body:message,revision:1)])
    return .result()
  }
}
#endif
