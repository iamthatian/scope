import SwiftUI

// Only identity and parent links are read by the production resolver.
struct Todo {
  let id = UUID()
  var trashed = false
  var parentID: String? = nil
}

@main @MainActor struct DropBench {
  static func main() {
    #if !LEGACY_LIST
    for count in [100, 1000, 10000] {
      let ids = (0..<count).map { _ in UUID() }
      let nodes = ids.indices.map { i in
        TaskHierarchyIndex.Node(section: 0, depth: i % 9, task: ids[i],
          parentID: i % 9 == 0 ? nil : ids[i - 1])
      }
      let start = CACurrentMediaTime()
      let index = TaskHierarchyIndex(nodes)
      let built = CACurrentMediaTime()
      var pixels: CGFloat = 0
      var sample: [TaskHierarchyGeometry] = []
      for row in nodes.indices {
        guard let owner = index.owner(at: row, collapsed: []) else { continue }
        let first = CGRect(x: 0, y: CGFloat(owner * 34), width: 600, height: 34)
        let last = CGRect(x: 0, y: CGFloat(index.ends[owner] * 34), width: 600, height: 34)
        let geometry = TaskHierarchyGeometry(depth: nodes[owner].depth, parent: first, last: last,
          placeholder: false, width: 600, rtl: false, scale: 2)
        precondition(geometry.wash.maxY - geometry.guide.maxY == 8)
        pixels += geometry.guide.height
        if row < 24 && nodes[row].depth < TaskRowMetrics.maxVisualDepth {
          sample.append(geometry)
        }
      }
      precondition(index.ends[0] == 8 && pixels > 0)
      let measured = CACurrentMediaTime()
      // Isolate raster cost from window-server timing. Paint a two-scale,
      // 24-row viewport while moving the single wash between branches.
      let bitmap = CGContext(data: nil, width: 1200, height: 1632, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      bitmap.scaleBy(x: 2, y: 2)
      let begin = CACurrentMediaTime()
      for frame in 0..<100 {
        bitmap.clear(CGRect(x: 0, y: 0, width: 600, height: 816))
        let active = frame % sample.count
        bitmap.setFillColor(gray: 0, alpha: 0.045)
        bitmap.addPath(CGPath(roundedRect: sample[active].wash, cornerWidth: 6, cornerHeight: 6, transform: nil))
        bitmap.fillPath()
        for (i, span) in sample.enumerated() {
          bitmap.setFillColor(gray: 0, alpha: active == i ? 0.45 : 0.135)
          bitmap.fill(span.guide)
        }
      }
      print(count, "rows, index ms", (built - start) * 1000,
        "owner and geometry ms", (measured - built) * 1000,
        "bitmap ms/frame", (CACurrentMediaTime() - begin) * 10)
    }
    #endif
    let drag = DragSessionCoordinator()
    let row = Todo()
    let other = Todo()
    func sample(_ y: CGFloat, target: Todo = row) -> Bool {
      #if BASELINE
      let decision = TaskListDropResolver.resolve(
        draggedIDs: drag.activeTaskIDSet, targetRow: target, targetDepth: 0,
        rowHeight: 40, location: .init(x: 30, y: y), allByID: [:],
        isManuallySorted: true, isGrouped: false, sectionID: nil, previousIndent: nil)
      #elseif LEGACY_LIST
      let decision = TaskListDropResolver.resolve(
        draggedIDs: drag.activeTaskIDSet, targetRow: target, targetDepth: 0,
        rowHeight: 40, location: .init(x: 30, y: y), allByID: [:],
        isManuallySorted: true, isGrouped: false, sectionID: nil, previousIndent: nil,
        previousProposal: drag.proposal)
      #else
      let decision = TaskListDropResolver.resolve(
        draggedIDs: drag.activeTaskIDSet, targetRow: target, targetDepth: 0,
        rowHeight: 40, location: .init(x: 30, y: y), allByID: [:],
        isManuallySorted: true, isGrouped: false, sectionID: nil,
        previousProposal: drag.proposal)
      #endif
      let changed = drag.proposal != decision.proposal
      drag.updateProposal(decision.proposal)
      return changed
    }
    for count in [1, 100, 1000] {
      let ids = (0..<count).map { _ in UUID() }
      drag.beginTaskDrag(ids: ids)
      precondition(drag.activeTaskIDSet.contains(ids[0]))
      var times = [Double]()
      for _ in 0..<11 {
        drag.updateProposal(.none)
        let start = CACurrentMediaTime()
        var changes = 0
        for i in 0..<2000 {
          if sample(i.isMultiple(of: 2) ? 19 : 21) { changes += 1 }
        }
        times.append((CACurrentMediaTime() - start) * 1000)
        #if BASELINE
        precondition(changes == 2000)
        #else
        precondition(changes == 1)
        #endif
      }
      print(count, "IDs, 2000 samples, median ms", times.sorted()[5])
      _ = sample(10)
      precondition(sample(26) && sample(14))
      precondition(sample(21, target: other))
      guard case .taskDestination(let destination) = drag.proposal,
        destination.afterID == other.id else { fatalError() }
      drag.cancelDrag()
      precondition(drag.activeTaskIDSet.isEmpty && drag.proposal == .none)
    }
  }
}
