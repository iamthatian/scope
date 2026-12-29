#if TASKS
import SwiftUI

struct HabitRoutine: View {
  @ObservedObject var w: TaskList
  let record: CollectionRecord
  let index: HabitIndex
  @SwiftUI.State private var draft = ""
  @FocusState private var focused: Bool

  var body: some View {
    let steps = record.habit?.steps ?? []
    let today = index.progress(record, on: .now)
    let done = Set(today.flatMap { index.entries[$0.id]?.checkIn?.completedSteps } ?? [])
    VStack(alignment: .leading, spacing: 8) {
      Text("Routine").font(.headline)
      ForEach(steps) { step in
        Button {
          guard let today else { return }
          let next = done.symmetricDifference([step.id])
          let complete = steps.allSatisfy { next.contains($0.id) }
          w.checkIn(today, amount: complete ? 1 : 0, steps: Array(next))
        } label: {
          Label(step.title, systemImage: done.contains(step.id) ? "checkmark.circle.fill" : "circle")
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
          .disabled(today == nil || record.habit?.paused == true || today?.goal.target != 1 || today?.goal.unit != .count)
          .haruContextMenu {
            HaruButton("Remove step", systemImage: "minus.circle", role: .destructive) {
              w.editHabit(record.id) { $0.steps?.removeAll { $0.id == step.id } }
            }
          }
      }
      if w.addingHabitStep == record.id {
        HStack {
          TextField("Step name", text: $draft).focused($focused).onSubmit { add() }
            .textFieldStyle(.plain).onAppear { focused = true }
          Button("Add") { add() }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          Button("Cancel") { w.addingHabitStep = nil; draft = "" }
        }
      } else {
        Button { w.addingHabitStep = record.id } label: { Label("Add step", systemImage: "plus") }
          .buttonStyle(.plain).foregroundStyle(.secondary)
      }
    }.disabled(record.habit?.stopped == true)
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
