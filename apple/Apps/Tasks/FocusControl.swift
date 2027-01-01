import SwiftUI

struct TaskFocusCommand: View {
  @ObservedObject var w: TaskList

  var body: some View {
    FocusAction(owner: w, pane: w.activePane)
  }

  private struct FocusAction: View {
    @ObservedObject var owner: TaskList
    @ObservedObject var pane: TaskList

    var body: some View {
      Button(owner.hasActiveFocus ? "Manage focus session" : "Start focus", systemImage: "timer") {
        pane.requestFocus()
      }
      .disabled(!pane.canOpenFocus)
    }
  }
}

struct FocusControl: View {
  @ObservedObject var w: TaskList

  var body: some View {
    Button { w.requestFocus() } label: {
      FocusLabel(w: w).padding(.horizontal, 6).frame(height: 26).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Manage focus session")
    .haruTooltip("Manage focus session")
    .haruRowPopover(requested: w.focusBinding(.manageActiveSession)) { _ in
      TaskFocusView(w: w).frame(width: 320, height: 410)
    }
  }
}

/// Pin setup to the selected row or card, keeping a named fallback for offscreen tasks.
struct CollectionFocusAction: View {
  @ObservedObject var w: TaskList

  var body: some View {
    if !w.showsTaskDetail, case .startFromCollection(let id) = w.focusRequest, let task = w.item(id) {
      GeometryReader { area in
        let point = w.taskWindow?.focusAnchor(for: id, in: w)
        HStack(spacing: 4) {
          Image(systemName: "play.fill")
          if point == nil { Text(task.name).lineLimit(1) }
        }
        .font(.callout)
        .padding(6)
        .background(.regularMaterial, in: Capsule())
        .accessibilityLabel("Start focus on \(task.name)")
        .haruRowPopover(requested: w.focusBinding(.startFromCollection(taskID: id))) { _ in
          TaskFocusView(w: w, target: id).frame(width: 320, height: 410)
        }
        .position(point ?? CGPoint(x: area.size.width / 2, y: area.size.height - 42))
      }
      .id(id)
    }
  }
}
