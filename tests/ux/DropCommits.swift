// Measure the model boundary separately from AppKit presentation. Requires
// a disposable library seeded with HARU_DATED=1 by TaskEvents.
import AppKit
@testable import HaruBench

@main @MainActor enum DropCommits {
  static func main() {
    precondition(ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-interactions.") == true)
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    let w = TaskList()
    w.browse(.all)
    w.setGrouping(nil)
    let ids = w.visible.map(\.id)
    precondition(ids.count >= 10)
    func wait(_ condition: () -> Bool) {
      let limit = Date(timeIntervalSinceNow: 5)
      while !condition() {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))
        precondition(Date() < limit, w.error ?? "Timed out")
      }
    }
    for mode in ["board", "matrix", "calendar", "timeline"] {
      for step in 0..<8 {
        let row = w.item(ids[0])!
        let forward = step.isMultiple(of: 2)
        var spec = TaskMoveSpec()
        let day = Calendar.current.startOfDay(for: Date())
        let destination = Calendar.current.date(byAdding: .day, value: forward ? 1 : 0, to: day)!
        if mode == "matrix" {
          spec.matrix = .init(quadrant: forward ? 0 : 3, dayEnd: day.addingTimeInterval(86400))
        } else if mode == "calendar" {
          spec.schedule = .set(destination)
        }
        let start = CACurrentMediaTime()
        var accepted = false
        if mode == "board" {
          var order = ids
          #if DROP_BASELINE
          if forward { order.swapAt(0, 1) }
          accepted = w.change(w.orderedItems(order), "boardRank")
          #else
          if !forward { order.swapAt(0, 1) }
          spec.orderField = "boardRank"
          spec.siblingIDs = order.map(\.uuidString)
          spec.anchorID = ids[1].uuidString
          spec.after = forward
          accepted = w.commitTaskDrop([row], spec: spec)
          #endif
        } else if mode == "timeline" {
          let edit = ScheduleEdit(edge: .move, days: forward ? 1 : -1)
          #if DROP_BASELINE
          accepted = w.change([row], "schedule", .interval(edit))
          #else
          accepted = w.submitDrop(action: "schedule", write: {
            try TaskAccess.change([row], "schedule", .interval(edit))
          })
          #endif
        } else {
          #if DROP_BASELINE
          accepted = w.commitTaskMove([row], spec: spec)
          #else
          accepted = w.commitTaskDrop([row], spec: spec)
          #endif
        }
        let response = CACurrentMediaTime()
        precondition(accepted, w.error ?? "Drop rejected")
        wait { w.item(row.id)?.revision != row.revision }
        let saved = CACurrentMediaTime()
        let updated = w.item(row.id)!
        switch mode {
        case "board":
          precondition((updated.boardRank! > (w.item(ids[1])?.boardRank ?? Int.max)) == forward)
        case "matrix": precondition(w.plan.matrix[forward ? 0 : 3].contains(row.id))
        default: precondition(Calendar.current.isDate(updated.scheduledStart!, inSameDayAs: destination))
        }
        print(mode, step, "accept", (response-start)*1000, "revision", (saved-start)*1000)
        fflush(stdout)
      }
    }
    // The same generic library and storage implementation is used by Notes.
    let notes = Library<Note>()
    let cards = Dictionary(uniqueKeysWithValues: (0..<300).map {
      ("c\($0)", BoardCard(text: "Example", x: CGFloat($0 * 10), y: 20))
    })
    let note = Note(board: cards, title: "Drag benchmark", revision: 1)
    try! Storage.write(note)
    notes.reload()
    for step in 0..<8 {
      var current = notes.item(note.id)!
      let revision = current.revision
      let start = CACurrentMediaTime()
      current.board?["c0"]?.y += 10
      #if DROP_BASELINE
      notes.save(current)
      #else
      current.modified = Date()
      current.revision += 1
      let snapshot = current
      precondition(notes.submitDrop(action: "edit details", write: {
        try Storage.write(snapshot, in: .notes, properties: true, updateLinks: false)
      }))
      #endif
      let accepted = CACurrentMediaTime()
      wait { notes.item(note.id)?.revision != revision }
      let saved = CACurrentMediaTime()
      precondition(notes.item(note.id)?.board?["c0"]?.y == CGFloat(30 + 10 * step))
      print("canvas", step, "accept", (accepted-start)*1000, "revision", (saved-start)*1000)
      fflush(stdout)
    }
    notes.reverseChange()
    precondition(notes.item(note.id)?.board?["c0"]?.y == 90)
    #if !DROP_BASELINE
    let old = w.visible
    let moving = old[2]
    let (spec, _) = w.makeMoveSpec(for: [moving], to: nil, parentID: nil,
      anchorID: old[0].id, after: false, includeOrdering: true)
    precondition(w.commitTaskDrop([moving], spec: spec))
    precondition(w.visible.first?.id == moving.id)
    wait { w.item(moving.id)?.revision != moving.revision }
    w.reload()
    precondition(w.visible.first?.id == moving.id)
    w.reverseChange()
    precondition(w.visible.map(\.id) == old.map(\.id))
    precondition(w.commitTaskDrop([moving], spec: spec))
    wait { w.error != nil }
    precondition(w.visible.map(\.id) == old.map(\.id) && w.dropSections == nil)
    print("All order, undo and conflict rollback passed")
    #endif
  }
}
