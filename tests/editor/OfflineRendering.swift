import CryptoKit
import AppKit

@main struct OfflineRendering {
  @MainActor static func main() async {
    _ = NSApplication.shared
    let renderer = InlineRenderer.shared
    func render(_ source: String, diagram: Bool, dark: Bool = false, display: Bool = true) async
      -> InlineRenderer.ResultImage?
    {
      await renderer.image(.init(source: source, diagram: diagram, display: display, size: 19, dark: dark))
    }
    // An edit can arrive or be undone while the first helper starts.
    let early = Task { await render("flowchart TD; Removed-->Now;", diagram:true) }
    await Task.yield()
    early.cancel()
    let removed = await early.value
    precondition(removed == nil)
    let first = await render("flowchart LR; First-->Paste;", diagram:true)
    precondition(first?.vector.contains("First") == true)
    precondition(renderer.hasIsolatedPreview)
    let invalid = [
      (false, #"\frac{1}{"#), (true, "not a diagram"),
      (true, String(repeating: "x", count: 1048577)),
    ]
    for (diagram, source) in invalid {
      let result = await render(source, diagram: diagram)
      precondition(result == nil, "Invalid input produced a preview")
    }
    let graph = "flowchart LR\n A[Draft] --> B[Publish]"
    let directive = "%%{init: {\n 'flowchart': {'rankSpacing': 150}\n}}%%\n"
    let header = "---\ntitle: Publishing\nconfig:\n  theme: forest\n---\n"
    for dark in [false, true] {
      guard let plain = await render(graph, diagram: true, dark: dark),
        let spaced = await render(directive + graph, diagram: true, dark: dark),
        let titled = await render(header + graph, diagram: true, dark: dark),
        let both = await render(header + directive + graph, diagram: true, dark: dark),
        let themed = await render("---\nconfig:\n  theme: forest\n---\n" + graph, diagram: true, dark: dark)
      else { fatalError("Configured Mermaid failed") }
      precondition(spaced.size.width > plain.size.width + 50, "Directive ignored")
      precondition(titled.size.height > plain.size.height, "Missing YAML title")
      precondition(both.size.width > titled.size.width + 50 && both.size.height > themed.size.height,
        "Combined settings were ignored: \(both.size), \(titled.size), \(themed.size)")
      precondition(themed.data != plain.data, "YAML theme ignored")
      let restricted = "%%{init: {'maxEdges': 0, 'maxTextSize': 1, 'securityLevel': 'sandbox'}}%%\n"
      let protected = await render(restricted + graph, diagram: true, dark: dark)
      precondition(protected?.data == plain.data, "Document overrode renderer policy")
    }
    let styles = "#A rect { fill: #ff00ff; stroke: navy; stroke-width: 4px; rx: 9px; } .node text { font-weight: bold; }"
    let yaml = "---\nconfig:\n  themeCSS: |\n    " + styles + "\n---\n"
    let initCSS = "%%{init: {'themeCSS': '" + styles + "'}}%%\n"
    let unsafe = ".node rect { fill: url(https://example.invalid/x); animation: spin; filter: blur(9px); }"
    guard let base = await render(graph, diagram:true),
      let styled = await render(yaml + graph, diagram:true),
      let legacy = await render(initCSS + graph, diagram:true),
      let blocked = await render("---\nconfig:\n  themeCSS: |\n    " + unsafe + "\n---\n" + graph, diagram:true)
    else { fatalError("CSS test failed to render") }
    precondition(styled.data != base.data && styled.data == legacy.data)
    precondition(styled.vector.contains("stroke-width: 4px") && styled.vector.contains("font-weight: bold"))
    precondition(blocked.data == base.data && !blocked.vector.contains("example.invalid"))
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:directory) }
    let key = SymmetricKey(size:.bits256)
    let id = Data("test".utf8)
    let disk = PreviewStore(directory:directory,key:key)
    await disk.write(styled,id:id)
    let reopened = await PreviewStore(directory:directory,key:key).read(id)
    precondition(reopened?.data == styled.data && reopened?.vector == styled.vector)
    let wrong = await PreviewStore(directory:directory,key:SymmetricKey(size:.bits256)).read(id)
    precondition(wrong == nil)
    let shared = InlineRenderer.Request(source:"graph LR; C-->D;",diagram:true,display:true,size:17,dark:false)
    let one = Task { await renderer.image(shared) }
    let two = Task { await renderer.image(shared) }
    func waitForListeners(_ count: Int) async {
      for _ in 0..<2000 {
        if renderer.activeListenerCount == count { return }
        try? await Task.sleep(for: .milliseconds(1))
      }
      preconditionFailure("Render listeners did not register")
    }
    await waitForListeners(2)
    one.cancel()
    let cancelled = await one.value
    let completed = await two.value
    precondition(cancelled == nil && completed != nil)
    let abandoned = Task { await render("graph TD; Cancel-->Now;", diagram:true) }
    await waitForListeners(1)
    abandoned.cancel()
    let dropped = await abandoned.value
    precondition(dropped == nil)
    // Queue two jobs behind a larger one. The visible request should win,
    // even when it arrived after the hidden request.
    let busy = Task {
      let tree = (1..<2500).map { "P\(($0-1)/2)-->P\($0)" }.joined(separator:"\n")
      return await render("flowchart TD\n" + tree, diagram:true)
    }
    try? await Task.sleep(for:.milliseconds(20))
    var order = [String]()
    let background = Task {
      let r = await renderer.image(.init(source:"graph LR; Hidden-->B;",diagram:true,display:true,size:17,dark:false),
        visible:{ false })
      precondition(r != nil)
      order.append("hidden")
    }
    try? await Task.sleep(for:.milliseconds(2))
    let foreground = Task {
      let r = await render("graph LR; Visible-->B;",diagram:true)
      precondition(r != nil)
      order.append("visible")
    }
    _ = await busy.value
    await foreground.value
    await background.value
    precondition(order == ["visible","hidden"])
    let diagrams = [
      "flowchart LR\n A[Draft] --> B{Ready?}\n B -->|Yes| C[Ship]",
      "sequenceDiagram\n Alice->>Bob: Hello\n Bob-->>Alice: Hi",
      "classDiagram\n Animal <|-- Dog", "pie\n \"A\" : 10\n \"B\" : 20",
      "stateDiagram-v2\n [*] --> Draft\n Draft --> Published",
      "erDiagram\n CUSTOMER ||--o{ ORDER : places",
      "gantt\n dateFormat YYYY-MM-DD\n Draft :2025-01-01, 2d",
    ]
    let math = [
      #"\frac{\sqrt{x}}{\alpha}+\int_0^1 x^2\,dx"#,
      #"\begin{pmatrix}1&2\\3&4\end{pmatrix}"#,
      #"\begin{aligned}a&=b\\c&=d\end{aligned}"#,
      #"\newcommand{\foo}[1]{#1^2}\foo{y}"#,
    ]
    for source in diagrams + math {
      let diagram = diagrams.contains(source)
      var light: Data?
      for dark in [false, true] {
        guard let result = await render(source, diagram: diagram, dark: dark, display: !dark),
          let bitmap = NSBitmapImageRep(data: result.data)
        else { fatalError("Missing image for \(source)") }
        var visible = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 3) {
          for x in stride(from: 0, to: bitmap.pixelsWide, by: 3) {
            if (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.4 { visible += 1 }
          }
        }
        precondition(visible > 10, "Blank image for \(source)")
        let cached = await render(source, diagram: diagram, dark: dark, display: !dark)
        precondition(cached === result)
        if !dark { light = result.data }
        else if source == diagrams.first { precondition(light != result.data) }
      }
    }
    print("Passed 22 offline previews and cache checks, 10 configuration checks, 3 rejected inputs, CSS, encrypted persistence, priority and cancellation")
  }
}
