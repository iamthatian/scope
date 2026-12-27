import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@_silgen_name("haru_notes_check") @MainActor func notesCheck() async -> String
@_silgen_name("haru_tasks_check") @MainActor func tasksCheck() async -> String
@_silgen_name("haru_journal_check") @MainActor func journalCheck() async -> String

#if os(macOS) && !HARU_SEARCH_WINDOW
@main enum MacChecks {
  @MainActor static func main() async {
    _ = NSApplication.shared
    var failed = false
    for check in [notesCheck, tasksCheck, journalCheck] {
      let line = await check()
      print("HARU_SEARCH", line)
      failed = failed || !line.hasPrefix("PASS")
    }
    if failed { exit(1) }
  }
}
#else

@_silgen_name("haru_search_bench")
private func runSearch(_ report: @convention(c) (UnsafePointer<CChar>) -> Void)

private final class Report: ObservableObject {
  @Published var lines = ["Preparing synthetic library…"]
  var started = false
}

@main
struct SearchBench: App {
  @StateObject private var report = Report()
  var body: some Scene {
    WindowGroup {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          Text("Haru Search").font(.title.bold())
          ForEach(report.lines.indices, id: \.self) { Text(report.lines[$0]).monospacedDigit() }
        }.padding().frame(maxWidth: .infinity, alignment: .leading)
      }
      #if os(macOS)
      .frame(minWidth: 760, minHeight: 820)
      #endif
      .onReceive(NotificationCenter.default.publisher(for: .init("HaruBenchLine"))) { message in
        if let line = message.object as? String { report.lines.append(line) }
      }
      .task {
        guard !report.started else { return }
        report.started = true
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = true
        #endif
        for check in [notesCheck, tasksCheck, journalCheck] {
          let line = await check()
          print("HARU_SEARCH", line)
          report.lines.append(line)
        }
        await Task.detached(priority: .userInitiated) {
          runSearch { bytes in
            let result = String(cString: bytes)
            print("HARU_SEARCH \(result)")
            DispatchQueue.main.async {
              NotificationCenter.default.post(name: .init("HaruBenchLine"), object: result)
            }
          }
        }.value
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = false
        #endif
      }
    }
  }
}
#endif
