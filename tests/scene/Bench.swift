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
                         weight:6,ink:points,pigment:"blue",pressure:points.indices.map { CGFloat($0)/63 }))
    }
  }
  return GraphSnapshot(nodes:nodes,edges:edges,conflicts:[],width:13000,height:8560,
                       cardWidth:220,cardHeight:154,ready:[],order:[],criticalPath:[],
                       criticalMinutes:nil,truncated:false)
}

private func checkPressure() {
  precondition(InkDynamics.normalized(2,maximum:0) == nil)
  precondition(InkDynamics.normalized(.nan,maximum:2) == nil)
  let samples = [-1,0,1,2,3,3].compactMap { InkDynamics.normalized(CGFloat($0), maximum:2) }
  precondition(samples == [0,0,0.5,1,1,1])
  for (i, expected) in [2,4,8,10,10].enumerated() {
    precondition(abs(InkDynamics.width(10,samples,i)-CGFloat(expected)) < 0.001)
  }
  precondition(InkDynamics.width(10,nil,0) == 10)
  precondition(InkDynamics.width(10,[0],0) == 10)
  NSLog("HARU_METAL simulated pressure PASS")
}

private struct Detail: View {
  let node: GraphSnapshot.Node
  let active: Bool
  var body: some View {
    if let samples = node.ink {
      Canvas { ctx, _ in
        for i in samples.indices.dropFirst() {
          var path = Path()
          path.move(to:CGPoint(x:samples[i-1][0],y:samples[i-1][1]))
          path.addLine(to:CGPoint(x:samples[i][0],y:samples[i][1]))
          ctx.stroke(path,with:.color(.blue),style:StrokeStyle(
            lineWidth:InkDynamics.width(node.weight ?? 3,node.pressure,i-1),lineCap:.round))
        }
      }
    } else {
      VStack {
        Text(node.title)
        Text(node.state).font(.caption)
      }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:10))
        .overlay(RoundedRectangle(cornerRadius:10).stroke(active ? Color.blue : .secondary))
    }
  }
}

@MainActor private struct Run: View {
  let names = ["Board 25%", "DAG 25%", "Board drag 100%", "DAG select 100%"]
  let scenes: [GraphSnapshot]
  let indices: [CanvasGeometry]
  @Environment(\.displayScale) var scale
  @GraphState private var phase = 0
  @GraphState private var results: [String] = []
  @GraphState private var failed = false
  @GraphState private var clock = Date()
  init() {
    checkPressure()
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
      TimelineView(.animation(minimumInterval: 1.0/60, paused: phase >= names.count || failed)) { context in
        frame(context.date.timeIntervalSince(clock))
      }.frame(width:360,height:420).clipped()
      ForEach(results, id: \.self) { result in Text(result).font(.caption.monospaced()).fixedSize(horizontal:false,vertical:true) }
      if phase < names.count { Text(names[phase]) }
      else { Button("Run again") { begin() } }
    }.padding(8).onAppear { begin() }
  }
  func frame(_ t: Double) -> some View {
    let i = min(phase,3)%2
    let detail = phase >= 2
    let z: CGFloat = detail ? 1 : 0.25
    let scene = scenes[i]
    let first = scene.nodes[0]
    let x = detail ? first.x - 20 : CGFloat(500 + 450*sin(t*1.7))
    let y = detail ? first.y - 20 : 18
    let origin = CGPoint(x:-x,y:-y)
    let rect = CGRect(x:x/z,y:y/z,width:360/z,height:420/z).insetBy(dx:-220/z,dy:-150/z)
    let nodes = indices[i].nodes.query(rect).map { scene.nodes[$0] }
    let edges = indices[i].edges.query(rect).map { scene.edges[$0] }
    let key = detail ? nodes[Int(t*4)%max(1,nodes.count)].key : nil
    let shift = detail && i == 0 ? CGFloat(40*sin(t*3)) : 0
    let moved = Set(["c0","c50","s0"])
    let lines = edges.map { e in
      guard shift != 0 && moved.contains(e.source) else { return e }
      var points = e.points
      points[0][0] += shift
      return GraphSnapshot.Edge(source:e.source,target:e.target,kind:e.kind,context:e.context,
                                blocking:e.blocking,points:points)
    }
    return ZStack(alignment:.topLeading) {
      DoodleSurface(graph:scene,visible:nodes,edges:lines,selectedKeys:[],overview:!detail,
        selection:key,highlight:[:],tint:i == 0 ? .blue : .green,origin:origin,zoom:z,
        scale:scale) { failed = true }
      if detail {
        ForEach(nodes,id: \.key) { node in
          let box = scene.box(node)
          let moving = moved.contains(node.key)
          Detail(node:node,active:moving || node.key == key)
            .frame(width:box.width,height:box.height)
            .position(x:box.midX-x+(moving ? shift : 0),y:box.midY-y)
        }
      }
    }
  }

  func begin() {
    phase = 0; results = []; clock = Date()
    let samples = SceneSamples.shared
    samples.complete = { line in
      let row = names[phase] + " " + line
      results.append(row)
      print("HARU_METAL \(row)")
      NSLog("HARU_METAL %@",row)
      phase += 1
      if phase < names.count { samples.reset(scenes[phase%2]) }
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
