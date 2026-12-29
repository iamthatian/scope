import SwiftUI

// Only identity and parent links are read by the production resolver.
struct Todo {
  let id = UUID()
  var parentID: String? = nil
}

@main @MainActor struct DropBench {
  static func main() {
    let drag = DragSessionCoordinator()
    let row = Todo()
    let other = Todo()
    func sample(_ y: CGFloat, target: Todo = row) -> Bool {
      #if BASELINE
      let decision = TaskListDropResolver.resolve(
        draggedIDs: drag.activeTaskIDSet, targetRow: target, targetDepth: 0,
        rowHeight: 40, location: .init(x: 30, y: y), allByID: [:],
        isManuallySorted: true, isGrouped: false, sectionID: nil, previousIndent: nil)
      #else
      let decision = TaskListDropResolver.resolve(
        draggedIDs: drag.activeTaskIDSet, targetRow: target, targetDepth: 0,
        rowHeight: 40, location: .init(x: 30, y: y), allByID: [:],
        isManuallySorted: true, isGrouped: false, sectionID: nil, previousIndent: nil,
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
