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
