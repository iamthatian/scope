import SwiftUI

struct TagActions<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  let rows: [Record]
  var body: some View {
    let tags = library.catalog.groups(.tag)
    if !tags.isEmpty {
      Menu("Add tag") {
        ForEach(tags) { tag in
          Button(library.catalog.label(tag.id)) { library.organize(rows, "tag", name: tag.id) }
        }
      }
      Menu("Remove tag") {
        ForEach(tags) { tag in
          Button(library.catalog.label(tag.id)) { library.organize(rows, "untag", name: tag.id) }
        }
      }
    }
  }
}
struct SelectionTools<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  let rows: [Record]
  var body: some View {
    if library.selecting {
      let selected = rows.filter { library.selection.contains($0.id) }
      Menu("\(selected.count) selected") {
        Button("Select all") { library.selection = Set(rows.map(\.id)) }
        Group {
          Menu("Move to") {
            Button("Unfiled") { library.organize(selected, "move") }
            ForEach(library.catalog.groups(library.kind.primary)) { group in
              Button(library.catalog.label(group.id)) {
                library.organize(selected, "move", name: group.id)
              }
            }
          }
          TagActions(library: library, rows: selected)
          if library.kind == .notes {
            Button("Archive") { library.organize(selected, "archive") }
            Button("Unarchive") { library.organize(selected, "unarchive") }
          }
          #if os(macOS)
            Button("Export selection…") { library.export(only: selected) }
          #endif
        }.disabled(selected.isEmpty)
      }
      Button("Done") { library.endSelection() }.help("End selection")
        .accessibilityLabel("End selection")
    } else {
      Button("Select") { library.selecting = true }
    }
  }
}

struct ChangeCommands<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  var body: some View {
    if let action = library.actionName {
      Button("Undo " + action.capitalized) {
        library.reverseChange()
      }.keyboardShortcut("z", modifiers: [.command, .option])
        .disabled(library.hasDrafts)
    }
    if let action = library.redoName {
      Button("Redo " + action.capitalized) { library.reverseChange(redo: true) }
        .keyboardShortcut("z", modifiers: [.command, .option, .shift])
        .disabled(library.hasDrafts)
    }
  }
}
