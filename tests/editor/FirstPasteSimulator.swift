// Standalone simulator probe. Launch one process per sample with an empty data container.
import SwiftUI

private let mode = ProcessInfo.processInfo.environment["HARU_PROBE_MODE"] ?? "demand"

@MainActor private final class Launch: NSObject, UIApplicationDelegate {
  var prep = 0.0
  func application(_ application: UIApplication,
                   didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    let start = CACurrentMediaTime()
    if mode == "warm" { InlineRenderer.shared.prepareForEditing() }
    prep = CACurrentMediaTime() - start
    return true
  }
}

@main struct FirstPasteSimulator: App {
  @UIApplicationDelegateAdaptor(Launch.self) private var launch
  var body: some Scene {
    WindowGroup { Probe(prep: launch.prep) }
  }

  private struct Probe: UIViewRepresentable {
    let prep: Double
    func updateUIView(_ view: UITextView, context: Context) {}
    func makeUIView(context: Context) -> UITextView {
      let view = UITextView()
      view.font = .preferredFont(forTextStyle:.body)
      view.text = "Diagram input test\n"
      _ = Task { @MainActor in
        while view.window == nil { try await Task.sleep(for:.milliseconds(10)) }
        view.layoutIfNeeded()
        let graph = "flowchart TD\n" + (1..<5000).map { "N\(($0-1)/2)-->N\($0)" }.joined(separator:"\n")
        // Start once the text view has been presented and can receive a paste.
        var earlyPeak = 0.0
        var tick = CACurrentMediaTime()
        let deadline = tick + (mode == "immediate" ? 0 : 0.25)
        while tick < deadline {
          try await Task.sleep(for: .milliseconds(8))
          let next = CACurrentMediaTime()
          earlyPeak = max(earlyPeak, (next - tick)*1000)
          tick = next
        }
        let start = CACurrentMediaTime()
        var last = start
        var intervals = [Double]()
        let typing = Task { @MainActor in
          while !Task.isCancelled {
            view.insertText("x")
            view.layoutIfNeeded()
            let now = CACurrentMediaTime()
            intervals.append((now-last)*1000)
            last = now
            try? await Task.sleep(for:.milliseconds(8))
          }
        }
        var valid = true
        if mode == "baseline" {
          try await Task.sleep(for:.seconds(1))
        } else {
          let result = await InlineRenderer.shared.image(.init(source: graph,diagram:true,display:true,size:18,dark:false))
          valid = result?.vector.contains("N4999") == true
        }
        let end = CACurrentMediaTime()
        typing.cancel()
        let count = intervals.count
        intervals.append((end-last)*1000)
        intervals.sort()
        valid = valid && count > 0 && view.text.filter { $0 == "x" }.count == count
        let report = String(format:"%@ ok=%d launch=%.1fms earlyPeak=%.1fms ready=%.1fms edits=%d p95=%.1fms max=%.1fms\n",
          mode,valid ? 1 : 0,prep*1000,earlyPeak,(end-start)*1000,count,intervals[intervals.count*95/100],intervals.last!)
        try report.write(to:URL.documentsDirectory.appending(path:"report.txt"),atomically:true,encoding:.utf8)
      }
      return view
    }
  }
}
