import SwiftUI

struct TaskUtilities: View {
  @ObservedObject var w: TaskList
  @ObservedObject var owner: TaskList
  @SwiftUI.State private var hovering = false

  var body: some View {
    HStack(spacing: 2) {
      if owner === w && owner.hasActiveFocus { FocusControl(w: owner) }
      if owner.secondPane != nil {
        Button { owner.closePane(w) } label: { Image(systemName: "xmark").frame(width: 26, height: 26) }
          .buttonStyle(.plain).accessibilityLabel("Close pane").haruTooltip("Close pane")
      } else {
        Button { w.accessoryVisible.toggle() } label: {
          ZStack(alignment: .trailing) {
            RoundedRectangle(cornerRadius: 2).stroke(lineWidth: 1.2).frame(width: 16, height: 12)
            RoundedRectangle(cornerRadius: 1).frame(width: 5, height: 8).padding(.trailing, 2)
          }
          .foregroundStyle(w.accessoryVisible ? Kind.tasks.tint : Color.secondary)
          .frame(width: 26, height: 26)
          .background(HaruColors.primaryTone(opacity: hovering ? 0.07 : 0), in: .rect(cornerRadius: 6))
          .contentShape(Rectangle())
        }
        .onHover { hovering = $0 }
        .buttonStyle(.plain)
        .haruTooltip(w.accessoryVisible ? "Hide contextual sidebar" : "Show contextual sidebar")
        .accessibilityLabel(w.accessoryVisible ? "Hide contextual sidebar" : "Show contextual sidebar")
        .keyboardShortcut(w.ownsKeyboard ? KeyboardShortcut("i", modifiers: [.command, .control]) : nil)
      }
    }
  }
}

struct TaskWorkspaceCommands: View {
  @ObservedObject var w: TaskList
  @AppStorage("TaskSidebarVisible") private var navigation = true
  var body: some View {
    Button(navigation ? "Hide Sidebar" : "Show Sidebar") { navigation.toggle() }
    Button(w.accessoryVisible ? "Hide Contextual Sidebar" : "Show Contextual Sidebar") {
      w.accessoryVisible.toggle()
    }.disabled(!w.canOpenBeside || w.showsTaskDetail)
    Menu("Open View Beside") {
      ForEach([Scope.inbox, .today, .upcoming, .all, .habits], id: \.self) { scope in
        Button(scope.label) { w.openBeside(.collection(scope)) }
      }
      ForEach(w.savedViews) { view in
        Button(view.name) { w.openBeside(.view(.saved(view.id))) }
      }
      ForEach(w.catalog.groups(.project)) { list in
        Button(list.name) { w.openBeside(.collection(.all, group: list.id)) }
      }
    }.disabled(!w.canOpenBeside)
    Button("Close Split") { w.closePane(w.activePane) }.disabled(w.secondPane == nil)
  }
}
