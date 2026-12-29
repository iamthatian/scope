import SwiftUI

private final class FoldState: ObservableObject {
  @Published var closed = Set<Int>()
}

struct Reading: View {
  let text: String
  var resolve: (UUID) -> Note? = { _ in nil }
  let edit: (Int) -> Void
  @StateObject private var folds = FoldState()
  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        ForEach(Writing.sections(text), id: \.offset) { section in
          if folds.closed.isDisjoint(with: section.parents) {
            if section.level > 0 {
              HStack {
                Button {
                  if !folds.closed.insert(section.offset).inserted {
                    folds.closed.remove(section.offset)
                  }
                } label: {
                  Label(
                    section.title,
                    systemImage: folds.closed.contains(section.offset)
                      ? "chevron.right" : "chevron.down"
                  )
                  .font(section.level == 1 ? .title2.bold() : .headline)
                }
                .haruTooltip(section.title).accessibilityValue(
                  folds.closed.contains(section.offset) ? "Collapsed" : "Expanded")
                Spacer()
                Button {
                  edit(section.offset)
                } label: {
                  Label("Edit section", systemImage: "pencil").labelStyle(.iconOnly)
                }
                .haruTooltip(String(localized: "Edit section"))
              }.buttonStyle(.plain)
            }
            if !folds.closed.contains(section.offset), !section.body.isEmpty {
              ForEach(section.parts.indices, id: \.self) { index in
                let part = section.parts[index]
                if let math = part.math {
                  Formula(markup: math)
                } else if let text = part.text {
                  Text(verbatim: text).textSelection(.enabled).frame(
                    maxWidth: .infinity, alignment: .leading)
                } else if let key = part.note, let id = UUID(uuidString: key),
                  let note = resolve(id), !note.trashed
                {
                  VStack(alignment: .leading) {
                    Label(note.name, systemImage: "doc.text").font(.headline)
                    Text(verbatim: note.body).textSelection(.enabled)
                  }.padding().background(.quaternary, in: .rect(cornerRadius: 10))
                } else {
                  Label("Unavailable note", systemImage: "doc.badge.ellipsis").foregroundStyle(
                    .secondary)
                }
              }
            }
          }
        }
      }
    }.onChange(of: text) { folds.closed.removeAll() }
  }
}

struct OccurrenceControls: View {
  let move: (Bool) -> Void
  var body: some View {
    HStack {
      Button {
        move(true)
      } label: {
        Label("Previous match", systemImage: "chevron.up")
      }
      .haruTooltip(String(localized: "Previous match"))
      .keyboardShortcut("g", modifiers: [.command, .shift])
      Button {
        move(false)
      } label: {
        Label("Next match", systemImage: "chevron.down")
      }
      .haruTooltip(String(localized: "Next match"))
      .keyboardShortcut("g", modifiers: .command)
    }.labelStyle(.iconOnly).buttonStyle(.plain)
  }
}
