import SwiftUI

struct FocusControl: View {
  @ObservedObject var w: TaskList

  var target: UUID? = nil

  var body: some View {
    Button { w.focusPresented.toggle() } label: {
      HStack(spacing: 6) {
        FocusLabel(w: w)
        if target != nil && !w.hasActiveFocus {
          Text("Start focus").font(.callout).foregroundStyle(.secondary)
        }
      }.padding(.horizontal, 6).frame(height: 26).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Focus")
    .haruTooltip("Focus")
    .haruAnchoredPopover(id: "task-focus-panel", isPresented: $w.focusPresented) {
      TaskFocusView(w: w, target: target).frame(width: 320, height: 410)
    }
  }
}

struct FocusLabel: View {
  @ObservedObject var w: TaskList

  var body: some View {
    HStack(spacing: 4) {
      Image(systemName: w.focusPausedAt == nil ? "timer" : "pause.circle")
      if let task = w.activeFocusTask, let start = task.focusStart {
        clock(start, (try? FocusPhase.plan(task)) ?? [])
      } else if let session = w.standaloneFocus {
        clock(session.start, session.phases)
      }
    }
    .foregroundStyle(w.hasActiveFocus ? Kind.tasks.tint : Color.secondary)
  }

  private func clock(_ start: Date, _ phases: [FocusPhase]) -> some View {
    FocusClock(start: start, phases: phases, pausedAt: w.focusPausedAt)
  }
}

// MenuBarExtra renders its label outside the normal window update cycle.
// A TimelineView there can continuously invalidate the AppKit status button.
private struct FocusClock: View {
  let start: Date
  let phases: [FocusPhase]
  let pausedAt: Date?
  @SwiftUI.State private var tick = Date()

  var body: some View {
      let now = pausedAt ?? tick
      let deadline = phases.first { $0.end > now }?.end ?? phases.last?.end
      let seconds = max(0, Int(deadline?.timeIntervalSince(now).rounded(.up) ?? now.timeIntervalSince(start)))
      Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
        .monospacedDigit().lineLimit(1).frame(width: 58)
        .task(id: pausedAt) {
          guard pausedAt == nil else { return }
          while !Task.isCancelled {
            tick = Date()
            try? await Task.sleep(for: .seconds(1))
          }
        }
  }
}
