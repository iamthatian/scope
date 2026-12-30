// Build in a separate iOS target with HARU_EDITOR_PROBE and
// CADisableMinimumFrameDurationOnPhone. No library, sync or clipboard access.
import SwiftUI
import UIKit

@main struct PhoneFrames: App {
  var body: some Scene { WindowGroup { Probe() } }

  struct Probe: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}
  }

  final class Controller: UIViewController {
    private let editor = makeEditorProbe(String(repeating: "Large document 한글 👋🏽 sample line for wrapping and scrolling.\n", count: 8000))
    private var link: CADisplayLink?
    private var last = 0.0
    private var intervals = [Double]()
    private var results = [String]()
    private var step = 0
    private var hz = 60
    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = .systemBackground
      view.addSubview(editor.0)
    }
    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      guard link == nil, results.isEmpty else { return }
      results.append(verifyEditorProbe() ? "editing PASS" : "editing FAIL")
      let display = CADisplayLink(target: self, selector: #selector(tick))
      link = display
      display.preferredFramesPerSecond = hz
      display.add(to: .main, forMode: .common)
    }
    @objc private func tick(_ display: CADisplayLink) {
      guard UIApplication.shared.applicationState == .active,
        let screen = view.window?.windowScene?.screen else {
        last = 0
        return
      }
      let now = CACurrentMediaTime()
      if step > 30 && last > 0 { intervals.append(1000 * (now - last)) }
      last = now
      let rect = view.safeAreaLayoutGuide.layoutFrame
      editor.0.frame = rect.insetBy(dx: CGFloat(abs(step % 80 - 40)), dy: 0)
      editor.0.contentOffset.y = CGFloat(step * 5)
      editor.0.layoutIfNeeded()
      step += 1
      guard intervals.count == 300 else { return }
      let late = intervals.filter { $0 > 1500 / Double(hz) }.count
      results.append("max \(screen.maximumFramesPerSecond) requested \(hz) samples 300 late \(late) p95ms \(intervals.sorted()[284])")
      if hz == 60 && screen.maximumFramesPerSecond >= 120 {
        hz = 120
        display.preferredFramesPerSecond = hz
        intervals.removeAll()
        step = 0
        return
      }
      display.invalidate()
      link = nil
      let output = results.joined(separator: "\n")
      editor.0.text = output
      editor.0.contentOffset = .zero
      do { try output.write(to: URL.documentsDirectory.appending(path: "frames.txt"), atomically: true, encoding: .utf8) }
      catch { editor.0.text = error.localizedDescription }
    }
  }
}
