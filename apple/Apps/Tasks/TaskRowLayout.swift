import Foundation

/// Widths are measured by the renderer. Candidate order controls placement,
/// while importance controls which representations survive compression.
enum TaskRowLayout {
  struct Candidate {
    let preferred: CGFloat
    let minimum: CGFloat
    let importance: Int
    var continuous = false
    var intermediate: CGFloat?
  }

  static func allocate(_ candidates: [Candidate], span: CGFloat, title: CGFloat,
    editing: Bool, gap: CGFloat = 8) -> [CGFloat] {
    // Focus changes the responder, never the available property widths.
    let protected = min(title, max(120, span * 0.4))
    var remaining = max(0, span - protected)
    var widths = Array(repeating: CGFloat.zero, count: candidates.count)
    let order = candidates.indices.sorted { candidates[$0].importance > candidates[$1].importance }
    func reserve(_ i: Int) {
      let minimum = candidates[i].minimum
      guard minimum > 0, minimum + gap <= remaining else { return }
      widths[i] = minimum
      remaining -= minimum + gap
    }
    func expand(_ i: Int, to desired: CGFloat) {
      guard widths[i] > 0 else { return }
      let extra = desired - widths[i]
      guard extra > 0, extra <= remaining || candidates[i].continuous else { return }
      let increase = min(remaining, extra)
      widths[i] += increase
      remaining -= increase
    }
    // Keep due times legible before spending space on supporting properties.
    for i in order where candidates[i].importance >= 60 { reserve(i) }
    for i in order where candidates[i].importance >= 90 {
      expand(i, to: candidates[i].intermediate ?? candidates[i].preferred)
    }
    for i in order where candidates[i].importance < 60 { reserve(i) }
    for i in order {
      expand(i, to: candidates[i].preferred)
      if let step = candidates[i].intermediate { expand(i, to: step) }
    }
    return widths
  }

  struct Labels {
    let count: Int
    let names: [CGFloat]
    // Measured +N widths indexed by the number of visible names.
    let overflow: [CGFloat]

    func fit(_ budget: CGFloat) -> (visible: Int, width: CGFloat) {
      for k in (0...min(3, names.count, count)).reversed() {
        let extra = k < count ? overflow[k] : 0
        let gaps = max(0, k - (k < count ? 0 : 1))
        let width = names.prefix(k).reduce(extra, +) + CGFloat(gaps * 4)
        if width <= budget { return (k, width) }
      }
      return (0, 0)
    }
  }
}
