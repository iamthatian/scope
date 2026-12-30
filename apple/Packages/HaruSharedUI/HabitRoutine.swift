#if TASKS
import SwiftUI

struct HabitRoutine: View {
  @ObservedObject var w: TaskList
  let record: CollectionRecord
  let index: HabitIndex
  @SwiftUI.State private var draft = ""

  var body: some View {
    let steps = record.habit?.steps ?? []
    let today = index.progress(record, on: .now)
    let done = Set(today.flatMap { index.entries[$0.id]?.checkIn?.completedSteps } ?? [])
    VStack(alignment: .leading, spacing: 8) {
      Text("Routine").font(.headline)
      ForEach(steps) { step in
        NativeChoice(label: step.title, title: step.title,
          symbol: done.contains(step.id) ? "checkmark.circle.fill" : "circle", expand: true, action: {
          guard let today else { return }
          let next = done.symmetricDifference([step.id])
          let complete = steps.allSatisfy { next.contains($0.id) }
          w.checkIn(today, amount: complete ? 1 : 0, steps: Array(next))
        })
          .accessibilityValue(done.contains(step.id) ? "Completed" : "Incomplete")
          .disabled(today == nil || record.habit?.paused == true || today?.goal.target != 1 || today?.goal.unit != .count)
          .haruContextMenu {
            HaruButton("Remove step", systemImage: "minus.circle", role: .destructive) {
              w.editHabit(record.id) { $0.steps?.removeAll { $0.id == step.id } }
            }
          }
      }
      if w.addingHabitStep == record.id {
        HStack {
          PopoverField(text: $draft, placeholder: "Step name", escape: cancel, submit: add)
          NativeChoice(label: "Add", title: "Add", action: add)
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          NativeChoice(label: "Cancel", title: "Cancel", action: cancel)
        }
      } else {
        NativeChoice(label: "Add step", title: "Add step", symbol: "plus", action: { w.addingHabitStep = record.id })
      }
    }.disabled(record.habit?.stopped == true)
  }

  private func cancel() {
    w.addingHabitStep = nil
    draft = ""
  }

  private func add() {
    let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { return }
    if w.editHabit(record.id, { $0.steps = ($0.steps ?? []) + [HabitStep(title: title)] }) {
      draft = ""
      w.addingHabitStep = nil
    }
  }
}
#endif
