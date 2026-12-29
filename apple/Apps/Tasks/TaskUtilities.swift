import SwiftUI

struct TaskUtilities: View {
  @ObservedObject var w: TaskList
  @ObservedObject var owner: TaskList
  @SwiftUI.State private var hovering = false

  var body: some View {
    HStack(spacing: 2) {
      if w.secondPane == nil {
        ChromeIconButton(systemImage: "rectangle.split.2x1",
          label: owner.secondPane == nil
            ? (w.paneLayout == .calendar ? "Split view" : "Split with Calendar") : "Close right pane",
          active: owner.secondPane != nil, tint: Kind.tasks.tint) { owner.toggleSplit() }
        FocusControl(w: owner)
      }
      Button { w.rightSidebarVisible.toggle() } label: {
        ZStack(alignment: .trailing) {
          RoundedRectangle(cornerRadius: 2).stroke(lineWidth: 1.2).frame(width: 16, height: 12)
          RoundedRectangle(cornerRadius: 1).frame(width: 5, height: 8).padding(.trailing, 2)
        }
        .foregroundStyle(w.rightSidebarVisible ? Kind.tasks.tint : Color.secondary)
        .frame(width: 26, height: 26)
        .background(HaruColors.primaryTone(opacity: hovering ? 0.07 : 0), in: .rect(cornerRadius: 6))
        .contentShape(Rectangle())
      }
      .onHover { hovering = $0 }
      .buttonStyle(.plain)
      .haruTooltip(w.rightSidebarVisible ? "Hide details" : "Show details")
      .accessibilityLabel(w.rightSidebarVisible ? "Hide details" : "Show details")
      .keyboardShortcut(w.ownsKeyboard ? KeyboardShortcut("i", modifiers: [.command, .control]) : nil)
    }
  }
}
