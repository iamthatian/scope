import AppKit
import SwiftUI

@main struct JournalTrackingCheck {
  @MainActor static func main() throws {
    precondition(
      ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-tracking.") == true
    )
    _ = NSApplication.shared
    let diary = Diary()
    let tracking = JournalTracking(w: diary)
    tracking.add("산책", "habit", Date())
    tracking.add("산책", "habit", Date())
    tracking.add("Birthday", "annual", Date())
    tracking.add("Flight", "countdown", Date())
    let fresh = Diary()
    precondition(fresh.items.filter { $0.tracking == "habit" }.count == 1)
    precondition(Set(fresh.items.compactMap(\.tracking)) == ["habit", "annual", "countdown"])
    let input = try JSONSerialization.data(withJSONObject: [
      "action": "tracking", "today": "2026-12-27",
      "rows": [
        ["name": "산책", "day": "2026-12-27", "tracking": "habit"],
        ["id": UUID().uuidString, "day": "2000-01-01", "tracking": "annual"],
      ],
    ])
    let output = haruCommand(input: String(decoding: input, as: UTF8.self))
    let report = try JSONDecoder().decode(JournalTracking.Report.self, from: Data(output.utf8))
    precondition(report.habits.first?.streak == 1 && report.dates.first?.days == 5)
    print("PASS Journal check-in deduplication, reload, annual rollover and countdown")
  }
}
