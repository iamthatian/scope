#if os(macOS)
import AppKit

@MainActor final class DisplayAudit: NSObject {
  private var previous: CFTimeInterval?
  private var gaps: [Double] = []
  private var cold: [Double] = []
  private var warm: [Double] = []
  private var visited = Set<TaskLayout>()
  private var link: CADisplayLink?

  func start(_ window: NSWindow, initial: TaskLayout) {
    visited.insert(initial)
    link = window.displayLink(target: self, selector: #selector(tick))
    link?.add(to: .main, forMode: .common)
  }

  @objc private func tick() {
    let now = CACurrentMediaTime()
    if let previous { gaps.append((now - previous) * 1000) }
    previous = now
  }

  func measure(from: TaskLayout, to: TaskLayout, _ work: () -> Void) {
    let start = CACurrentMediaTime()
    work()
    guard from != to else { return }
    let elapsed = (CACurrentMediaTime() - start) * 1000
    if visited.insert(to).inserted { cold.append(elapsed) } else { warm.append(elapsed) }
  }

  func finish() {
    link?.invalidate()
    for (label, values) in [("first activation", cold), ("repeat activation", warm), ("display link gaps", gaps)] {
      guard let peak = values.max() else { print("No samples for", label); continue }
      print(String(format: "%@ n=%d max=%.2fms over8=%d over16=%d", label, values.count, peak,
        values.filter { $0 > 1000 / 120.0 }.count, values.filter { $0 > 1000 / 60.0 }.count))
    }
  }
}
#else
import UIKit

/// A display-link gap is evidence of a late callback, not a GPU present time.
@MainActor final class DisplayAudit: NSObject {
  private var callback: (() -> Void)?
  @objc private func tick() { callback?() }

  func run(_ scroll: UIScrollView, window: UIWindow, model: AppModel) async -> String {
    var log = "count \(model.visible.count) size \(scroll.bounds.size) maxHz \(window.screen.maximumFramesPerSecond)"
    func footprint() -> Int {
      var info = task_vm_info_data_t()
      var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
      let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
          task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
      }
      return status == KERN_SUCCESS ? Int(info.phys_footprint / 1048576) : -1
    }
    func report(_ label: String, _ values: [Double]) {
      let times = values.sorted()
      let p95 = times[Int(ceil(Double(times.count) * 0.95)) - 1]
      log += String(format: "\n%@ n=%d median=%.3f p95=%.3f max=%.3f over5=%d over8=%d over16=%d MiB=%d",
        label, times.count, times[(times.count-1)/2], p95, times.last!, times.filter { $0 > 5 }.count,
        times.filter { $0 > 1000.0/120 }.count, times.filter { $0 > 1000.0/60 }.count, footprint())
    }
    let top = scroll.contentOffset
    let rows = model.visible
    guard rows.count == 1000 else { return "FAIL " + log }
    for hz in [60,120] {
      var previous: Double?
      var gaps = [Double]()
      var costs = [Double]()
      let rate = Float(min(hz, window.screen.maximumFramesPerSecond))
      let link = CADisplayLink(target: self, selector: #selector(tick))
      link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
      await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        callback = {
          let i = costs.count
          if let previous { gaps.append((link.timestamp - previous) * 1000) }
          previous = link.timestamp
          let start = CACurrentMediaTime()
          let step = i % 100
          scroll.contentOffset = CGPoint(x: top.x, y: top.y + CGFloat(min(step+1,99-step))*48)
          window.layoutIfNeeded()
          CATransaction.flush()
          costs.append((CACurrentMediaTime()-start)*1000)
          if costs.count == 300 {
            link.invalidate()
            self.callback = nil
            done.resume()
          }
        }
        link.add(to: .main, forMode: .common)
      }
      report("scroll-\(hz)", costs)
      let median = gaps.sorted()[gaps.count/2]
      log += String(format: " requested=%.0f observedHz=%.1f gapsOver1.5x=%d intervals=%d",
        rate, 1000/median, gaps.filter { $0 > median*1.5 }.count, gaps.count)
    }
    func measure(_ name: String, _ action: (Int) -> Void) async {
      var times = [Double]()
      for i in 0..<24 {
        let start = CACurrentMediaTime()
        autoreleasepool { action(i); window.layoutIfNeeded(); CATransaction.flush() }
        times.append((CACurrentMediaTime()-start)*1000)
        try? await Task.sleep(for: .milliseconds(35))
      }
      report(name, times)
    }
    await measure("selection") { _ in model.toggleSelection(rows[0].id, in: rows) }
    model.endSelection()
    await measure("open-layout") { i in
      model.selected = rows[i].id
      let editor = UITextView(frame: CGRect(x: 0, y: 0, width: 360, height: 340))
      editor.font = .preferredFont(forTextStyle: .body)
      editor.text = rows[i].body
      Formatting.render(editor.textStorage, base: editor.font!, range: NSRange(location: 0, length: editor.textStorage.length))
      editor.layoutIfNeeded()
      _ = editor.sizeThatFits(CGSize(width: 360, height: CGFloat.greatestFiniteMagnitude))
    }
    model.selected = nil
    await measure("edit-save") { _ in
      var row = model.item(rows[0].id)!
      row.body += "가"
      model.save(row)
    }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let bytes = UIGraphicsImageRenderer(size: CGSize(width: 2048, height: 1536), format: format)
      .jpegData(withCompressionQuality: 0.9) { context in
        UIColor.blue.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 2048, height: 1536))
      }
    await measure("thumbnail") { _ in precondition(ImagePreview.thumbnail(bytes) != nil) }
    if model.error != nil || !model.selection.isEmpty { return "FAIL " + log }
    return log
  }
}

#endif
