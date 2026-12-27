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
  let paragraph: (String) -> Void
  let list: (String) -> Void
  let wrap: (String) -> Void
  let fold, unfold: () -> Void
  let jump: (Int) -> Void
  let find: () -> Void
  let insert: (String) -> Void
  let link: () -> Void
  let source: () -> Void
  let pastePlain: () -> Void
  var body: some View {
    Menu {
      Section("Text") {
        Button("Bold", systemImage: "bold") { wrap("**") }
        Button("Italic", systemImage: "italic") { wrap("*") }
        Button("Strikethrough", systemImage: "strikethrough") { wrap("~~") }
        Button("Inline code", systemImage: "chevron.left.forwardslash.chevron.right") { wrap("`") }
      }
      Section("Lists") {
        Button("Bulleted list", systemImage: "list.bullet") { list("• ") }
        Button("Numbered list", systemImage: "list.number") { list("1. ") }
        Button("Checklist", systemImage: "checklist") { list("- [ ] ") }
      }
      Menu("Paragraph") {
        Button("Heading") { paragraph("# ") }
        Button("Subheading") { paragraph("## ") }
        Button("Quote") { paragraph("> ") }
        Button("Body") { paragraph("") }
      }
      Menu("Insert") {
        Button("Link…", action: link)
        Button("Copy item link", action: copyReference)
        Button("Copy paragraph link", action: copyBlock)
        Menu("Table") {
          Button("Insert table") { insert("table") }
          Button("Add row") { insert("row") }
          Button("Add column") { insert("column") }
        }
        Menu("Templates") {
          ForEach(templates) { template in
            Button(template.name) { applyTemplate(template.body) }
          }
          Button("Manage templates…", action: manageTemplates)
        }
        Button("Code block") { insert("code") }
        Button("Divider") { insert("divider") }
        if let extract { Button("Extract selection into a note", action: extract) }
        if !notes.isEmpty {
          Menu("Embed note") { ForEach(notes) { note in Button(note.name) { embed(note) } } }
        }
        Button("Insert display equation") { insert("formula") }
        Button("Convert selection to Unicode math") { insert("notation") }
        Button("Footnote") { insert("footnote") }
      }
      Menu("Editor") {
        Button("Toggle Markdown source", action: source)
        Button("Paste plain text", action: pastePlain)
        Button("Find and Replace…", action: find)
        if bodyText.contains("#") {
          Button("Fold or unfold section", action: fold).keyboardShortcut(
            "[", modifiers: [.command, .option])
          Button("Expand all sections", action: unfold)
          Menu("Outline") {
            ForEach(Storage.outline(bodyText), id: \.offset) { heading in
              Button(String(repeating: "  ", count: heading.level - 1) + heading.title) {
                jump(heading.offset)
              }
            }
          }
        }
      }
    } label: {
      Label("Format", systemImage: "textformat").labelStyle(.iconOnly)
    }
    .help("Format, find and navigate")
    #if os(macOS)
      .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    #endif
  }
}
