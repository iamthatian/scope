import Foundation

// swiftc -O apple/Packages/HaruCloudKit/SyncRefresh.swift tests/ux/SyncRefreshTests.swift -o build/SyncRefreshTests
@main @MainActor struct SyncRefreshTests {
  final class Events {
    var values = [String]()
  }

  static func main() async throws {
    let events = Events()
    let refresh = SyncRefresh(
      notify: { events.values.append("notify") },
      report: { events.values.append($0 ?? "reload") })
    refresh.finishFetch()
    precondition(events.values.isEmpty)
    for _ in 0..<10 { refresh.changed() }
    precondition(events.values.isEmpty)
    refresh.finishFetch()
    refresh.finishFetch()
    precondition(events.values == ["notify", "reload"])

    events.values = []
    refresh.changed()
    refresh.report("paused")
    try await Task.sleep(for: .milliseconds(220))
    precondition(events.values == ["notify", "reload", "paused"])

    events.values = []
    // A stream without an end event must still become visible.
    refresh.changed()
    for _ in 0..<12 {
      try await Task.sleep(for: .milliseconds(20))
      if !events.values.isEmpty { break }
      refresh.changed()
    }
    precondition(events.values == ["notify", "reload"])
    refresh.finishFetch()
    precondition(events.values.count == 2)
    print("PASS sync refresh batching, deadline, failure ordering and cancellation")
  }
}
