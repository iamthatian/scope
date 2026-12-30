#if targetEnvironment(simulator)
import EventKit
import SwiftUI

// A separate test-only bundle. Only write to a new local calendar in Simulator.
@main struct EventKitDrop: App {
  init() {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString).path
    precondition(setenv("HARU_TEST_DIR", root, 1) == 0)
  }

  var body: some Scene {
    WindowGroup {
      Text("Checking calendar drop").task {
        do {
          try await check()
          print("PASS EventKit move, duration, reload and cleanup")
          fflush(stdout)
          exit(0)
        } catch {
          print("FAIL", error)
          fflush(stdout)
          exit(1)
        }
      }
    }
  }

  @MainActor private func check() async throws {
    let model = AppleCalendar()
    try model.connectAuthorized()
    defer { model.disconnect() }
    let store = EKEventStore()
    guard let source = store.sources.first(where: { $0.sourceType == .local }) else {
      throw CocoaError(.fileWriteNoPermission)
    }
    let calendar = EKCalendar(for: .event, eventStore: store)
    calendar.title = "Drag test " + UUID().uuidString
    calendar.source = source
    try store.saveCalendar(calendar, commit: true)
    do {
      let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(36000)
      let event = EKEvent(eventStore: store)
      event.calendar = calendar
      event.title = calendar.title
      event.startDate = start
      event.endDate = start.addingTimeInterval(2700)
      try store.save(event, span: .thisEvent)
      let id = event.eventIdentifier!
      let target = start.addingTimeInterval(4500)
      model.refresh()
      guard model.moveEvent(identifier: id, to: target) else { throw CocoaError(.fileWriteUnknown) }
      let deadline = Date().addingTimeInterval(5)
      while EKEventStore().event(withIdentifier: id)?.startDate != target {
        try await Task.sleep(for: .milliseconds(50))
        guard Date() < deadline else { throw CocoaError(.fileWriteUnknown) }
      }
      model.refresh()
      let matches = model.events.filter { $0.identifier == id }
      guard matches.count == 1, matches.first?.start == target,
        matches.first?.end == target.addingTimeInterval(2700) else { throw CocoaError(.fileReadCorruptFile) }
    } catch {
      try store.removeCalendar(calendar, commit: true)
      throw error
    }
    try store.removeCalendar(calendar, commit: true)
  }
}
#endif
