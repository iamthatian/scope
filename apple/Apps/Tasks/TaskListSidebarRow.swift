import SwiftUI

struct ListIconButton: View {
  let list: CollectionRecord
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: list.listIconName)
        .font(.system(size: 13))
        .foregroundStyle(list.listTintColor)
        .frame(width: 18, height: 24)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Edit icon and color for \(list.name)")
    .haruTooltip("Icon & color")
  }
}

extension View {
  // Keep the original label in layout so the draft never resizes its neighbors.
  func listRenameOverlay(
    w: TaskList, list: CollectionRecord, target: ListRenameTarget, selection: Binding<ListRenameTarget?>
  ) -> some View {
    let editing = selection.wrappedValue == target
    return self
      .opacity(editing ? 0 : 1)
      .allowsHitTesting(!editing)
      .accessibilityHidden(editing)
      .overlay {
        if editing {
          ListRenameField(w: w, list: list, target: target, selection: selection)
            .padding(.leading, target == .sidebar(list.id) ? -4 : 0)
        }
      }
  }
}
