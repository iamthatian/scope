import SwiftUI
import UIKit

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
      .onReceive(NotificationCenter.default.publisher(for: .init("HaruBenchLine"))) { message in
        if let line = message.object as? String { report.lines.append(line) }
      }
      .task {
        guard !report.started else { return }
        report.started = true
        UIApplication.shared.isIdleTimerDisabled = true
        await Task.detached(priority: .userInitiated) {
          runSearch { bytes in
            let result = String(cString: bytes)
            print("HARU_SEARCH \(result)")
            DispatchQueue.main.async {
              NotificationCenter.default.post(name: .init("HaruBenchLine"), object: result)
            }
          }
        }.value
        UIApplication.shared.isIdleTimerDisabled = false
      }
    }
  }
}
