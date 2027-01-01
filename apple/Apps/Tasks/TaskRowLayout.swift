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
    let protected = min(editing ? span : title, max(120, span * (editing ? 0.6 : 0.4)))
    var remaining = max(0, span - protected)
    var widths = Array(repeating: CGFloat.zero, count: candidates.count)
    let order = candidates.indices.sorted { candidates[$0].importance > candidates[$1].importance }
    for i in order {
      let minimum = candidates[i].minimum
      guard minimum > 0, minimum + gap <= remaining else { continue }
      widths[i] = minimum
      remaining -= minimum + gap
    }
    for i in order where widths[i] > 0 {
      let extra = candidates[i].preferred - widths[i]
      if extra > remaining && !candidates[i].continuous {
        if let step = candidates[i].intermediate, step > widths[i], step - widths[i] <= remaining {
          remaining -= step - widths[i]
          widths[i] = step
        }
        continue
      }
      let increase = min(remaining, extra)
      widths[i] += increase
      remaining -= increase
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
