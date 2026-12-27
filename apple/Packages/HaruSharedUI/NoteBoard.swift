#if NOTES
import SwiftUI

private struct CardDraft: Identifiable {
  let id: String
  let original: BoardCard?
  var text: String
}

struct NoteBoard: View {
  @ObservedObject var w: Notebook
  let id: UUID
  @ObservedObject private var privacy = Privacy.shared
  @Environment(\.dismiss) private var dismiss
  @GraphState private var selected: String?
  @GraphState private var draft: CardDraft?
  @GraphState private var scale: CGFloat = 1
  @GestureState private var magnification: CGFloat = 1
  @GestureState private var move: (String, CGSize)?
  @GraphState private var connecting: String?
  @GraphState private var conflict = false

  private var zoom: CGFloat { min(2, max(0.25, scale * magnification)) }
  private var cards: [String: BoardCard] { w.item(id)?.board ?? [:] }

  var body: some View {
    NavigationStack {
      VStack {
        if !privacy.locked, let row = w.item(id), !row.trashed {
          controls
          if let error = w.error { Text(error).foregroundStyle(.red) }
          if cards.isEmpty {
            ContentUnavailableView("Empty whiteboard", systemImage: "square.on.square",
              description: Text("Add a card or pin another note to start."))
          } else {
            board
          }
        }
      }
      .padding().navigationTitle("Whiteboard")
      .toolbar { Button("Done") { dismiss() } }
      .sheet(item: $draft) { value in
        BoardEditor(value: value) { text in
          guard cards[value.id] == value.original else { return false }
          var card = value.original ?? newCard()
          card.text = text
          save(value.id, card)
          selected = value.id
          draft = nil
          return true
        }
      }
      .alert("The board changed. Try again.", isPresented: $conflict) {}
    }
    .onChange(of: privacy.locked) {
      if privacy.locked { draft = nil; dismiss() }
    }
    #if os(macOS)
    .frame(minWidth: 620, idealWidth: 900, minHeight: 440, idealHeight: 640)
    #endif
  }

  private var controls: some View {
    HStack {
      Button("Add card", systemImage: "plus") {
        draft = CardDraft(id: UUID().uuidString, original: nil, text: "")
      }
      Menu {
        ForEach(w.items.filter { !$0.trashed && $0.id != id }) { note in
          Button(note.name) {
            var card = newCard()
            card.note = note.id.uuidString
            let key = UUID().uuidString
            save(key, card)
            selected = key
          }
        }
      } label: { Label("Pin note", systemImage: "pin") }
      Spacer()
      Button("Zoom out", systemImage: "minus.magnifyingglass") { scale = max(0.25, scale / 1.25) }
      Button("\(Int(zoom * 100))%") { scale = 1 }.monospacedDigit()
      Button("Zoom in", systemImage: "plus.magnifyingglass") { scale = min(2, scale * 1.25) }
    }.labelStyle(.iconOnly).buttonStyle(.borderless)
  }

  private var board: some View {
    let snapshot = scene()
    return VStack {
      GraphViewport(graph: snapshot, selection: selected, focus: nil, zoom: zoom,
                    highlight: [:], tint: Kind.notes.tint) { node in
        tile(node)
      }
      .simultaneousGesture(MagnifyGesture().updating($magnification) { value, state, _ in
        state = value.magnification
      }.onEnded { scale = min(2, max(0.25, scale * $0.magnification)) })
      if connecting != nil {
        HStack {
          Text("Choose a destination card.")
          Button("Cancel") { connecting = nil }
        }
      } else if let key = selected, let card = cards[key] {
        HStack {
          if let note = card.note {
            Button("Open note") {
              if let row = w.item(UUID(uuidString: note)), !row.trashed {
                dismiss()
                w.reveal(row)
              }
            }
          } else {
            Button("Edit") { draft = CardDraft(id: key, original: card, text: card.text) }
          }
          if card.target != nil {
            Button("Disconnect") { var next = card; next.target = nil; save(key, next) }
          } else if cards.count > 1 {
            Button("Connect") { connecting = key }
          }
          Spacer()
          Button("Remove", role: .destructive) { save(key, nil); selected = nil }
        }
      } else {
        Text("Select a card to edit it. Drag its handle to move it.").font(.caption)
      }
    }
  }

  private func tile(_ node: GraphSnapshot.Node) -> some View {
    let key = node.key
    let original = cards[key]
    return VStack(alignment: .leading, spacing: 4) {
      Image(systemName: "line.3.horizontal")
        .frame(maxWidth: .infinity, minHeight: 28).contentShape(Rectangle())
        .foregroundStyle(.secondary)
        .gesture(DragGesture(coordinateSpace: .global).updating($move) { value, state, _ in
          state = (key, value.translation)
        }.onEnded { value in
          guard let original, cards[key] == original else { conflict = true; return }
          save(key, moved(original, value.translation))
        })
      Button {
        if let source = connecting, source != key, var card = cards[source] {
          card.target = key
          save(source, card)
          connecting = nil
        }
        selected = key
      } label: {
        Text(node.title).font(zoom < 0.6 ? .title2.bold() : .body)
          .multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .contentShape(Rectangle())
      }.buttonStyle(.plain)
    }.padding(12).frame(width: 220, height: 154)
      .background(original?.note == nil ? Color.yellow.opacity(0.19) : Kind.notes.tint.opacity(0.16),
                  in: .rect(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).stroke(
        selected == key ? Kind.notes.tint : .secondary.opacity(0.25), lineWidth: 2))
  }

  private func moved(_ card: BoardCard, _ delta: CGSize) -> BoardCard {
    var next = card
    next.x = min(100000, max(0, card.x + delta.width / zoom))
    next.y = min(100000, max(0, card.y + delta.height / zoom))
    return next
  }

  private func newCard() -> BoardCard {
    let anchor = selected.flatMap { cards[$0] }
    var card = BoardCard(text: "", x: anchor.map { $0.x + 260 } ?? 300, y: anchor?.y ?? 300)
    if card.x > 100000 { card.x = 300 }
    let existing = cards.values
    while existing.contains(where: { abs($0.x-card.x) < 220 && abs($0.y-card.y) < 154 }) {
      card.y += 190
      if card.y > 100000 { card.y = 300; card.x += 260 }
      if card.x > 100000 { break }
    }
    return card
  }

  private func save(_ key: String, _ card: BoardCard?) {
    guard !privacy.locked, var row = w.item(id), !row.trashed else { return }
    var next = row.board ?? [:]
    next[key] = card
    if card == nil {
      for source in next.keys where next[source]?.target == key { next[source]?.target = nil }
    }
    row.board = next.isEmpty ? nil : next
    w.save(row)
  }

  private func scene() -> GraphSnapshot {
    var values = cards
    if let (key, delta) = move, let original = values[key] { values[key] = moved(original, delta) }
    var nodes = [GraphSnapshot.Node]()
    var edges = [GraphSnapshot.Edge]()
    var width: CGFloat = 1600, height: CGFloat = 1200
    for key in values.keys.sorted() {
      guard let card = values[key] else { continue }
      var title = card.text
      if let ref = card.note {
        if let note = w.item(UUID(uuidString: ref)), !note.trashed { title = note.name }
        else { title = "Unavailable note" }
      }
      nodes.append(.init(key: key, id: key, title: title, state: "linked", domain: .notes,
                         revision: nil, x: card.x, y: card.y))
      width = max(width, card.x + 820)
      height = max(height, card.y + 754)
      guard let target = card.target, let end = values[target] else { continue }
      let dx = end.x - card.x, dy = end.y - card.y
      let distance = max(abs(dx) / 110, abs(dy) / 77)
      guard distance > 2 else { continue }
      let points = [[card.x + 110 + dx / distance, card.y + 77 + dy / distance],
                    [end.x + 110 - dx / distance, end.y + 77 - dy / distance]]
      edges.append(.init(source: key, target: target, kind: "related", context: nil,
                         blocking: false, points: points))
    }
    return GraphSnapshot(nodes: nodes, edges: edges, conflicts: [], width: width, height: height,
      cardWidth: 220, cardHeight: 154, ready: [], order: [], criticalPath: [],
      criticalMinutes: nil, truncated: false)
  }
}

private struct BoardEditor: View {
  @GraphState var value: CardDraft
  let commit: (String) -> Bool
  @Environment(\.dismiss) private var dismiss
  @GraphState private var changed = false
  @FocusState private var focused: Bool
  var body: some View {
    VStack {
      TextEditor(text: $value.text).focused($focused).frame(minHeight: 140)
      if changed { Text("Card changed elsewhere. Copy your text before closing.") }
      HStack {
        Button("Cancel") { dismiss() }
        Spacer()
        Button("Save") { changed = !commit(value.text) }
          .disabled(value.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    value.text.utf8.count > 65536)
          .keyboardShortcut(.defaultAction)
      }
    }.padding().frame(minWidth: 280).onAppear { focused = true }
  }
}
#endif
