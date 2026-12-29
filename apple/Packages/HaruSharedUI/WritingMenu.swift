import SwiftUI

struct WritingMenu: View {
  var extract: (() -> Void)?
  var notes: [Note] = []
  var embed: (Note) -> Void = { _ in }
  let bodyText: String
  let templates: [CollectionRecord]
  let manageTemplates: () -> Void
  let applyTemplate: (String) -> Void
  let copyReference: () -> Void
  let copyBlock: () -> Void
  let style: (WritingAction) -> Void
  let fold, unfold: () -> Void
  let jump: (Int) -> Void
  let find: () -> Void
  let insert: (String) -> Void
  let source: () -> Void
  let pastePlain: () -> Void
  var body: some View {
    HaruActionPopover {
      HaruActionGroup("Insert") {
        HaruButton("Copy link", action: copyReference)
        HaruButton("Copy paragraph link", action: copyBlock)
        HaruActionGroup("Table") {
          HaruButton("Insert table") { style(WritingAction.table) }
          HaruButton("Add row") { insert("row") }
          HaruButton("Add column") { insert("column") }
        }
        HaruActionGroup("Templates") {
          ForEach(templates) { template in
            HaruButton(verbatim: template.name) { applyTemplate(template.body) }
          }
          HaruButton("Manage templates…", action: manageTemplates)
        }
        ForEach([WritingAction.code, WritingAction.divider]) { action in
          HaruButton(verbatim: action.title, systemImage: action.symbol) { style(action) }
        }
        if let extract { HaruButton("Extract selection into a note", action: extract) }
        if !notes.isEmpty {
          HaruActionGroup("Embed note") { ForEach(notes) { note in HaruButton(verbatim: note.name) { embed(note) } } }
        }
        HaruButton("Insert display equation") { insert("formula") }
        HaruButton("Convert selection to Unicode math") { insert("notation") }
        HaruButton("Footnote") { insert("footnote") }
      }
      HaruActionGroup("Text styles") {
        ForEach(WritingAction.all) { action in
          HaruButton(verbatim: action.title, systemImage: action.symbol) { style(action) }
        }
      }
      Section("Editor") {
        HaruButton("Toggle Markdown source", action: source)
        HaruButton("Paste plain text", action: pastePlain)
        HaruButton("Find and Replace…", action: find)
        if bodyText.contains("#") {
          HaruButton("Fold or unfold section", action: fold).keyboardShortcut(
            "[", modifiers: [.command, .option])
          HaruButton("Expand all sections", action: unfold)
          HaruActionGroup("Outline") {
            ForEach(Storage.outline(bodyText), id: \.offset) { heading in
              HaruButton(verbatim: String(repeating: "  ", count: heading.level - 1) + heading.title) {
                jump(heading.offset)
              }
            }
          }
        }
      }
    } label: {
      Label("Writing tools", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
    }
    .haruTooltip(String(localized: "Insert, find and navigate"))
    #if os(macOS)
      .fixedSize()
    #endif
  }
}
