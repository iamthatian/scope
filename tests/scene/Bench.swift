import SwiftUI
import HaruScene
import Metal

typealias GraphState<T> = SwiftUI.State<T>
enum Kind: String, Decodable, Sendable { case tasks = "Tasks", notes = "Notes" }
struct EntityRef { let domain: Kind; let id: UUID }

@MainActor final class SceneSamples {
  static let shared = SceneSamples()
  var id: UUID?
  var start = 0.0, last = 0.0
  var frames = [Double](), cpu = [Double](), gpu = [Double]()
  var warm = 0
  var complete: ((String) -> Void)?

  func record(id: UUID, cpu time: Double, gpu ns: UInt64, count: Int) {
    guard id == self.id, count > 0 else { return }
    let now = CACurrentMediaTime()
    defer { last = now }
    if warm < 30 { warm += 1; start = now; return }
    frames.append((now-last)*1000)
    cpu.append(time*1000)
    if ns > 0 { gpu.append(Double(ns)/1e6) }
    if frames.count == 180 {
      self.id = nil
      func pct(_ samples: [Double], _ q: Double) -> String {
        guard !samples.isEmpty else { return "n/a" }
        return String(format:"%.3f", samples.sorted()[Int(Double(samples.count-1)*q)])
      }
      let result = String(format:"%.1f updates/s", 180/(now-start)) +
        " · interval p50/p95 " + pct(frames,0.5) + "/" + pct(frames,0.95) +
        " ms · CPU p95 " + pct(cpu,0.95) + " ms · GPU p95 " + pct(gpu,0.95) +
        " ms · GPU samples " + String(gpu.count)
      DispatchQueue.main.async { self.complete?(result) }
    }
  }
  func reset(_ scene: GraphSnapshot) {
    id = scene.sceneID
    frames = []; cpu = []; gpu = []; warm = 0
  }
}

private func whiteboard() -> GraphSnapshot {
  var nodes = [GraphSnapshot.Node]()
  var edges = [GraphSnapshot.Edge]()
  for i in 0..<2000 {
    let x = CGFloat(i%50)*260 + 12, y = CGFloat(i/50)*214 + 12
    nodes.append(.init(key: "c\(i)", id: "\(i)", title: "Idea", state: "linked",
                       domain: .notes, revision: nil, x: x, y: y))
    if i%50 > 0 {
      edges.append(.init(source: "c\(i-1)", target: "c\(i)", kind: "related", context: nil,
                         blocking: false, points: [[x-40,y+77],[x,y+77]]))
    }
    if i%2 == 0 {
      var points = [[CGFloat]]()
      for k in 0..<64 { points.append([CGFloat(k)*3, 17 + 12*sin(CGFloat(k)*0.3)]) }
      nodes.append(.init(key:"s\(i)", id:"s\(i)", title:"Ink", state:"ink", domain:.notes,
                         revision:nil,x:x,y:y+156,objectWidth:196,objectHeight:36,
                         weight:6,ink:points,pigment:"blue"))
    }
  }
  return GraphSnapshot(nodes:nodes,edges:edges,conflicts:[],width:13000,height:8560,
                       cardWidth:220,cardHeight:154,ready:[],order:[],criticalPath:[],
                       criticalMinutes:nil,truncated:false)
}

@MainActor private struct Run: View {
  let scenes: [GraphSnapshot]
  let indices: [CanvasGeometry]
  @Environment(\.displayScale) var scale
  @GraphState private var phase = 0
  @GraphState private var results: [String] = []
  @GraphState private var failed = false
  @GraphState private var clock = Date()
  init() {
    let data = try! Data(contentsOf: Bundle.main.url(forResource:"layout",withExtension:"json")!)
    let dag = try! JSONDecoder().decode(GraphSnapshot.self, from: data)
    scenes = [whiteboard(),dag]
    indices = scenes.map(CanvasGeometry.init)
  }
  var body: some View {
    VStack {
      Text(MTLCreateSystemDefaultDevice()?.name ?? "NO METAL").font(.headline)
      Text("360 × 420 pt @\(Int(scale))x · 180 samples")
      if failed { Text("METAL FAILED").foregroundStyle(.red) }
      TimelineView(.animation(paused: phase >= 2 || failed)) { context in
        let i = min(1,phase)
        let t = context.date.timeIntervalSince(clock)
        let x = CGFloat(500 + 450*sin(t*1.7))
        let origin = CGPoint(x:-x,y:-18)
        let rect = CGRect(x:x/0.25,y:72,width:1440,height:1680).insetBy(dx:-40,dy:-40)
        let scene = scenes[i]
        let nodes = indices[i].nodes.query(rect).map { scene.nodes[$0] }
        let edges = indices[i].edges.query(rect).map { scene.edges[$0] }
        DoodleSurface(graph:scene,visible:nodes,edges:edges,selectedKeys:[],overview:true,
          selection:nil,highlight:[:],tint:i == 0 ? .blue : .green,origin:origin,zoom:0.25,
          scale:scale) { failed = true }
      }.frame(width:360,height:420).clipped()
      ForEach(results, id: \.self) { result in Text(result).font(.caption.monospaced()).fixedSize(horizontal:false,vertical:true) }
      if phase < 2 { Text(phase == 0 ? "Whiteboard" : "DAG") }
      else { Button("Run again") { begin() } }
    }.padding(8).onAppear { begin() }
  }
  func begin() {
    phase = 0; results = []; clock = Date()
    let samples = SceneSamples.shared
    samples.complete = { line in
      let row = (phase == 0 ? "Whiteboard " : "DAG ") + line
      results.append(row)
      print("HARU_METAL \(row)")
      NSLog("HARU_METAL %@",row)
      phase += 1
      if phase < 2 { samples.reset(scenes[phase]) }
    }
    samples.reset(scenes[0])
  }
}

@main struct SceneBench: App {
  var body: some Scene {
    WindowGroup {
      Run()
        #if os(macOS)
        .frame(width:540,height:710)
        #endif
    }
  }
}
