import AppKit
import SwiftUI
#if SIDEBAR_MODULE
@testable import HaruBench
#endif

@MainActor private final class SidebarFrames: NSObject {
  // Display-link callbacks and presentation-layer positions, not GPU present times.
  var samples: [(Double, CGFloat)] = []
  weak var testedPanel: TaskSidebarHost?
  @objc func tick(_ link: CADisplayLink) {
    samples.append((CACurrentMediaTime(), testedPanel?.host.layer?.presentation()?.transform.m41 ?? 0))
  }

  func exercise(_ window: NSWindow, model: AppModel, detail: Bool, hz: Int) {
    func hosts(_ view: NSView) -> [TaskSidebarHost] {
      if let host = view as? TaskSidebarHost { return [host] }
      return view.subviews.flatMap(hosts)
    }
    let all = hosts(window.contentView!).sorted { $0.frame.width < $1.frame.width }
    precondition(all.count == 2, "Expected two sliding panels")
    let link = window.displayLink(target: self, selector: #selector(tick))
    let rate = Float(hz)
    link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
    link.add(to: .main, forMode: .common)
    defer { link.invalidate() }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.18))
    for (index, panel) in all.enumerated() {
      testedPanel = panel
      let left = index == 0
      for show in [left, !left] {
        samples.removeAll(keepingCapacity: true)
        let start = CACurrentMediaTime()
        if left { UserDefaults.standard.set(show, forKey: "TaskSidebarVisible") }
        else { model.rightSidebarVisible = show }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.42))
        let distance = panel.frame.width + (left ? 0 : 28)
        let moving = samples.filter { abs($0.1) > 0.1 && abs($0.1) < distance - 0.1 }
        let gaps = zip(samples, samples.dropFirst()).map { ($1.0 - $0.0) * 1000 }.sorted()
        precondition(!gaps.isEmpty, "No display callbacks")
        let median = gaps[gaps.count / 2]
        let delay = ((moving.first?.0 ?? start) - start) * 1000
        print(detail ? "editor" : "list", left ? "left" : "right", show ? "open" : "close",
          "requested", hz, "observed", Int((1000 / median).rounded()), "moving", moving.count,
          "first ms", Int(delay), "p95 gap", gaps[gaps.count * 95 / 100], "max", gaps.last!,
          "late", gaps.filter { $0 > 1500 / Double(hz) }.count)
        fflush(stdout)
        precondition(panel.shown == show && panel.host.isHidden != show)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
          let positions = moving.map { abs($0.1) }
          precondition(Set(positions).count >= hz / 10, "Too few intermediate positions")
          precondition(zip(positions, positions.dropFirst()).allSatisfy {
            show ? $1 <= $0 + 1 : $1 >= $0 - 1
          }, "Panel reversed direction")
        }
      }
    }
  }
}

// Compile with the Tasks HARU_BENCH sources and run with an isolated test library.
@main @MainActor struct TaskSidebarSmoke {
  static func main() {
    precondition(ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-interactions.") == true)
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    UserDefaults.standard.set(false, forKey: "TaskSidebarVisible")
    let model = AppModel()
    precondition(model.ready)
    model.browse(.inbox)
    model.create("Consolidated planning and interaction design")
    model.layout = .list
    model.selected = nil
    model.rightSidebarVisible = true
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1440, height: 800),
      styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    let desktop = taskDesktop(model)
    window.contentView = desktop
    window.alphaValue = 0.01
    window.orderBack(nil)
    defer { window.orderOut(nil) }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
    let bar = desktop.subviews.compactMap { $0 as? TaskToolbar }.first!
    let title = bar.subviews.first { $0.accessibilityLabel() == Scope.inbox.label }!
    for show in [true, false] {
      UserDefaults.standard.set(show, forKey: "TaskSidebarVisible")
      let end = Date().addingTimeInterval(0.5)
      var previous = bar.frame.minX + title.frame.minX
      repeat {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.008))
        desktop.layoutSubtreeIfNeeded()
        let x = bar.frame.minX + title.frame.minX
        precondition(x >= 199, "Title overlapped navigation at \(x)")
        precondition(show ? x >= previous - 1 : x <= previous + 1, "Title reversed direction")
        precondition(bar.hitTest(CGPoint(x: 90, y: 22)) == nil)
        previous = x
      } while Date() < end
      precondition(show ? bar.frame.minX >= 210 : bar.frame.minX < 1)
    }
    let frames = SidebarFrames()
    let maximum = window.screen?.maximumFramesPerSecond ?? 60
    print("Display maximum", maximum)
    func editor(in view: NSView) -> ListTextView? {
      if let text = view as? ListTextView, text.string.contains("Planning and interaction") { return text }
      return view.subviews.lazy.compactMap { editor(in: $0) }.first
    }
    let selection = NSRange(location: 23, length: 140)
    for detail in [false, true] {
      if detail {
        let row = model.visible.first!
        model.binding(row, \.body).wrappedValue = String(repeating: "Planning and interaction design for the document editor. ", count: 18)
        model.selected = row.id
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        guard let text = editor(in: desktop) else { fatalError("Missing task editor") }
        text.setSelectedRange(selection)
      }
      for hz in [60, 120] where hz <= maximum {
        frames.exercise(window, model: model, detail: detail, hz: hz)
        if detail { precondition(editor(in: desktop)?.selectedRange() == selection) }
      }
    }
    for _ in 0..<4 {
      model.rightSidebarVisible.toggle()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.045))
    }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.28))
    guard let panel = frames.testedPanel else { fatalError("Inspector was remounted") }
    precondition(model.rightSidebarVisible && panel.shown == true && !panel.host.isHidden, "Inspector disappeared")
    let finalX = panel.host.layer?.presentation()?.transform.m41 ?? 0
    precondition(abs(finalX) < 0.1, "Inspector stopped offscreen at \(finalX)")
    print("PASS sidebar motion, title clearance, hit testing, text selection and rapid reversals")
  }
}
