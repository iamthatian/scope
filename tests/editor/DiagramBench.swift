import AppKit
import QuartzCore

@main struct DiagramBench {
  @MainActor static func main() async {
    _ = NSApplication.shared
    let env = ProcessInfo.processInfo.environment
    let renderer = InlineRenderer.shared
    let startup = CACurrentMediaTime()
    if env["HARU_COLD_CONTROL"] == "1" { renderer.prepareForEditing() }
    let setup = (CACurrentMediaTime()-startup)*1000
    if let seconds = env["HARU_FIRST_DELAY"].flatMap(Int.init), seconds > 0 {
      try? await Task.sleep(for: .seconds(seconds))
    }
    let editor = NSTextView(frame: NSRect(x:0,y:0,width:560,height:200))
    let firstEdit = CACurrentMediaTime()
    editor.insertText("x",replacementRange:editor.selectedRange())
    editor.layoutSubtreeIfNeeded()
    print(String(format:"Text view initial edit: %.1fms",(CACurrentMediaTime()-firstEdit)*1000))
    var cases = [(String,String,Bool)]()
    for count in [100, 500, 1000, 2500, 5000, 5001] {
      let graph = "flowchart TD\n" + (1..<count).map { "N\(($0-1)/2)-->N\($0)" }.joined(separator:"\n")
      cases.append(("tree-\(count)",graph,count <= 5000))
    }
    cases.append(("chain-5000", "flowchart LR\n" + (0..<5000).map { "X\($0)" }.joined(separator:"-->"),true))
    cases.append(("sequence-1000","sequenceDiagram\n"+String(repeating:"Alice->>Bob: Message\n",count:1000),true))
    cases.append(("source-968k","flowchart LR\n A-->B\n" + String(repeating:"%% padding 0123456789\n",count:44000),true))
    cases.append(("source-over","flowchart LR\n A-->B\n" + String(repeating:"%% padding 0123456789\n",count:50000),false))
    if let size = env["HARU_FIRST_ONLY"] {
      cases = cases.filter { $0.0 == "tree-" + size }
      precondition(cases.count == 1)
      print(String(format:"startup=%.1fms",setup))
    }
    for (name, graph, expected) in cases {
      let request = InlineRenderer.Request(source:graph,diagram:true,display:true,size:18,dark:false)
      let start = CACurrentMediaTime()
      var last = start, lags = [Double]()
      let typing = Task { @MainActor in
        while !Task.isCancelled {
          editor.insertText("x",replacementRange:editor.selectedRange())
          editor.layoutSubtreeIfNeeded()
          let now = CACurrentMediaTime()
          lags.append((now-last)*1000)
          last = now
          try? await Task.sleep(for:.milliseconds(8))
        }
      }
      let image = await renderer.image(request)
      let end = CACurrentMediaTime()
      typing.cancel()
      lags.append((end-last)*1000)
      lags.sort()
      let hit = await renderer.image(request)
      let warm = CACurrentMediaTime()
      print(String(format:"%@: bytes=%d ok=%d render=%.1fms repeat=%.1fms ticks=%d p95=%.1fms max=%.1fms",
        name,graph.utf8.count,image == nil ? 0 : 1,(end-start)*1000,(warm-end)*1000,lags.count,lags[lags.count*95/100],lags.last!))
      fflush(stdout)
      precondition((image != nil) == expected && (hit != nil) == expected)
    }
  }
}
