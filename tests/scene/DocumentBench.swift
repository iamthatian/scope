import Foundation

// Measure only the new adapter. Keep the original presentation benchmark
// independent of construction, decoding, attachment loading and database I/O.
@main struct DocumentBench {
  @inline(never) static func project(_ id: UUID, _ cards: [String: BoardCard]) -> CanvasDocument {
    CanvasDocument.whiteboard(id: id, cards: cards)
  }

  static func main() {
    let id = UUID()
    var cards = [String: BoardCard]()
    let points: [[CGFloat]] = (0..<64).map { [CGFloat($0)*3, 17 + 12*sin(CGFloat($0)*0.3)] }
    let pressure = points.indices.map { CGFloat($0)/63 }
    for i in 0..<2000 {
      let x = CGFloat(i%50)*260 + 12, y = CGFloat(i/50)*214 + 12
      cards["c\(i)"] = BoardCard(text: "Idea", x: x, y: y,
        target: i%50 == 49 ? nil : "c\(i+1)")
      if i%2 == 0 {
        cards["s\(i)"] = BoardCard(text: "", x: x, y: y+156, ink: points, weight: 6,
          pigment: "blue", pressure: pressure)
      }
    }
    var times = [Double]()
    for step in 0..<210 {
      cards["c0"]?.x = CGFloat(step)
      let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
      let doc = project(id, cards)
      let elapsed = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e6
      precondition(doc.elements.count == 4960 && doc.elements[1960].x == CGFloat(step))
      if step >= 30 { times.append(elapsed) }
    }
    times.sort()
    print(String(format: "CanvasDocument 3000 objects + 1960 links, 180 samples p50 %.3f ms p95 %.3f ms",
                 times[89], times[170]))
  }
}
