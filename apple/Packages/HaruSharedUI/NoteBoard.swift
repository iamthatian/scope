#if NOTES
  import SwiftUI
  import ImageIO
  import UniformTypeIdentifiers
  import PhotosUI

  private enum BoardMode: String, CaseIterable {
    case pan, draw, erase, select
    var icon: String {
      switch self {
      case .pan: "hand.draw"
      case .draw: "pencil.tip"
      case .erase: "eraser"
      case .select: "rectangle.dashed"
      }
    }
  }

  private func inkColor(_ name: String?) -> Color {
    switch name {
    case "red": .red
    case "blue": .blue
    case "green": .green
    default: .primary
    }
  }

  private struct BoardPhoto: View {
    let w: Notebook
    let id: UUID
    let key: String
    @GraphState private var image: CGImage?
    @GraphState private var failed = false
    @GraphState private var attempt = 0

    nonisolated static func thumbnail(_ bytes: Data) -> CGImage? {
      guard let src = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
      return CGImageSourceCreateThumbnailAtIndex(
        src, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 1024,
          kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }
    var body: some View {
      Group {
        if let image {
          Image(decorative: image, scale: 1).resizable().scaledToFit()
        } else if failed {
          Button("Retry image") { attempt += 1 }
        } else {
          ProgressView()
        }
      }.task(id: key + String(attempt)) {
        failed = false
        image = nil
        do {
          let data = try w.file(key, for: id)
          let decoded = await Task.detached { Self.thumbnail(data) }.value
          guard !Task.isCancelled else { return }
          image = decoded
          failed = decoded == nil
        } catch { failed = true }
      }
    }
  }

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
    @GraphState private var group = Set<String>()
    @GraphState private var mode = BoardMode.pan
    @GraphState private var pigment = "ink"
    @GraphState private var weight: CGFloat = 3
    @GraphState private var importing = false
    @GraphState private var photo: PhotosPickerItem?
    @GraphState private var cached: GraphSnapshot?
    @GraphState private var multiselect = false
    @GraphState private var draft: CardDraft?
    @GraphState private var scale: CGFloat = 1
    @GestureState private var magnification: CGFloat = 1
    @GestureState private var move: (String, CGSize)?
    @GraphState private var showMap = false
    @GraphState private var findCard = false
    @GraphState private var jump = 0
    @GraphState private var connecting: String?
    @GraphState private var conflict = false

    private var zoom: CGFloat { min(2, max(0.25, scale * magnification)) }
    private var cards: [String: BoardCard] { w.item(id)?.board ?? [:] }

    var body: some View {
      NavigationStack {
        VStack {
          if !privacy.locked, let row = w.item(id), !row.trashed {
            controls
            tools
            if let error = w.error { Text(error).foregroundStyle(.red) }
            if cards.isEmpty && mode != .draw {
              ContentUnavailableView(
                "Empty whiteboard", systemImage: "square.on.square",
                description: Text("Add a card or pin another note to start."))
            } else {
              board
            }
          }
        }
        .padding().navigationTitle("Whiteboard")
        .toolbar { Button("Done") { dismiss() } }
        .sheet(isPresented: $findCard) {
          if !privacy.locked, let cached {
            GraphNavigator(graph: cached, title: "Find on board") { node in
              mode = .pan
              multiselect = false
              connecting = nil
              group = []
              selected = node.key
              scale = 1
              jump += 1
            }
          }
        }
        .sheet(item: $draft) { value in
          BoardEditor(value: value) { text in
            guard cards[value.id] == value.original else { return false }
            var card = value.original ?? newCard()
            card.text = text
            save(value.id, card)
            mode = .pan
            multiselect = false
            group = []
            selected = value.id
            draft = nil
            return true
          }
        }
        .alert("The board changed. Try again.", isPresented: $conflict) {}
      }
      .onChange(of: w.items, initial: true) {
        cached = scene()
        group.formIntersection(cards.keys)
        if let key = selected, cards[key] == nil { selected = nil }
      }
      .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
        do {
          let url = try result.get()
          let access = url.startAccessingSecurityScopedResource()
          defer { if access { url.stopAccessingSecurityScopedResource() } }
          guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size <= 32 * 1024 * 1024
          else {
            w.error = "Choose an image up to 32 MiB."
            return
          }
          let data = try Data(contentsOf: url)
          let name = url.lastPathComponent
          Task { await addImage(data, name) }
        } catch { w.error = error.localizedDescription }
      }
      .task(id: photo) {
        guard let photo else { return }
        do {
          if let data = try await photo.loadTransferable(type: Data.self) {
            await addImage(data, "Photo")
          } else {
            w.error = "Unable to load the selected photo."
          }
        } catch { if !Task.isCancelled { w.error = error.localizedDescription } }
        if !Task.isCancelled { self.photo = nil }
      }
      .onChange(of: privacy.locked) {
        if privacy.locked {
          draft = nil
          dismiss()
        }
      }
      #if os(macOS)
        .frame(minWidth: 620, idealWidth: 900, minHeight: 440, idealHeight: 640)
      #endif
    }

    private func addImage(_ data: Data, _ name: String) async {
      guard data.count <= 32 * 1024 * 1024 else {
        w.error = "Choose an image up to 32 MiB."
        return
      }
      guard await Task.detached(operation: { BoardPhoto.thumbnail(data) != nil }).value else {
        w.error = "Unsupported image."
        return
      }
      guard !Task.isCancelled, !privacy.locked, let row = w.item(id), !row.trashed else { return }
      do {
        var card = newCard()
        card.image = String(try w.stageFile(data, for: id).dropFirst("haru-file:".count))
        card.text = name
        let key = UUID().uuidString
        save(key, card)
        mode = .pan
        multiselect = false
        group = []
        selected = key
      } catch { w.error = error.localizedDescription }
    }

    private var controls: some View {
      HStack {
        Button("Add card", systemImage: "plus") {
          draft = CardDraft(id: UUID().uuidString, original: nil, text: "")
        }
        Menu {
          PhotosPicker(selection: $photo, matching: .images, preferredItemEncoding: .current) {
            Label("Photo Library", systemImage: "photo.on.rectangle")
          }
          Button("Choose file", systemImage: "folder") { importing = true }
        } label: {
          Label("Add image", systemImage: "photo")
        }
        Menu {
          ForEach(w.items.filter { !$0.trashed && $0.id != id }) { note in
            Button(note.name) {
              var card = newCard()
              card.note = note.id.uuidString
              let key = UUID().uuidString
              save(key, card)
              mode = .pan
              multiselect = false
              group = []
              selected = key
            }
          }
        } label: {
          Label("Pin note", systemImage: "pin")
        }
        Menu {
          Button("Undo", systemImage: "arrow.uturn.backward") { w.reverseChange() }
            .disabled(w.actionName == nil || w.hasDrafts)
          Button("Redo", systemImage: "arrow.uturn.forward") { w.reverseChange(redo: true) }
            .disabled(w.redoName == nil || w.hasDrafts)
        } label: {
          Label("Edit history", systemImage: "arrow.uturn.backward.circle")
        }
        Spacer()
        Button("Zoom out", systemImage: "minus.magnifyingglass") { scale = max(0.25, scale / 1.25) }
        Menu {
          Button("Actual size") { scale = 1 }
          Button("Find on board", systemImage: "magnifyingglass") { findCard = true }
          Toggle("Minimap", isOn: $showMap)
          Button("Zoom to selection") { scale = 1; jump += 1 }.disabled(selected == nil)
        } label: { Text("\(Int(zoom * 100))%").monospacedDigit() }
        Button("Zoom in", systemImage: "plus.magnifyingglass") { scale = min(2, scale * 1.25) }
      }.labelStyle(.iconOnly).buttonStyle(.borderless)
    }

    private var tools: some View {
      HStack {
        Picker("Tool", selection: $mode) {
          ForEach(BoardMode.allCases, id: \.self) { option in
            Label(option.rawValue.capitalized, systemImage: option.icon).tag(option)
          }
        }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 250)
          .onChange(of: mode) {
            connecting = nil
            if mode != .pan {
              multiselect = false
              selected = nil
              group = []
            }
          }
        if mode == .draw {
          Menu {
            Picker("Color", selection: $pigment) {
              ForEach(["ink", "blue", "red", "green"], id: \.self) { Text($0.capitalized) }
            }
            Picker("Width", selection: $weight) {
              ForEach([2, 3, 6, 12], id: \.self) { Text("\($0) pt").tag(CGFloat($0)) }
            }
          } label: {
            Image(systemName: "circle.fill").foregroundStyle(inkColor(pigment))
          }
        } else if mode == .pan {
          Button(
            "Select multiple",
            systemImage: multiselect ? "checkmark.circle.fill" : "checkmark.circle"
          ) {
            multiselect.toggle()
            if multiselect {
              group = Set([selected].compactMap { $0 })
              selected = nil
              connecting = nil
            } else {
              group = []
            }
          }.labelStyle(.iconOnly)
        }
      }
    }

    private var input: CanvasTool? {
      guard mode != .pan else { return nil }
      return CanvasTool(
        mode: mode == .draw ? .ink : mode == .erase ? .erase : .marquee,
        color: inkColor(pigment), weight: weight
      ) { points, hits, pressure in
        switch mode {
        case .draw:
          guard let first = points.first else { return }
          let pad = weight / 2 + 2
          let x = max(0, (points.map(\.x).min() ?? first.x) - pad)
          let y = max(0, (points.map(\.y).min() ?? first.y) - pad)
          var path = points.map { [$0.x - x, $0.y - y] }
          if path.count < 2 || path.allSatisfy({ $0 == path.first }) {
            path = [[first.x - x, first.y - y], [first.x - x + 0.01, first.y - y]]
          }
          save(
            UUID().uuidString,
            BoardCard(
              text: "", x: x, y: y, ink: path,
              weight: weight, pigment: pigment, pressure: pressure?.count == path.count ? pressure : nil))
        case .erase: remove(hits)
        case .select:
          mode = .pan
          group = hits
          multiselect = true
        case .pan: break
        }
      }
    }

    private func choose(_ key: String) {
      if multiselect {
        if !group.insert(key).inserted { group.remove(key) }
        return
      }
      if let source = connecting, source != key, var card = cards[source], cards[key]?.ink == nil {
        card.target = key
        save(source, card)
        connecting = nil
      }
      selected = key
    }

    private var board: some View {
      let needsRefresh =
        selected.map { key in cached?.nodes.contains(where: { $0.key == key }) != true } ?? false
      let snapshot = !needsRefresh ? (cached ?? scene()) : scene()
      return VStack {
        GraphViewport(
          graph: snapshot, selection: selected, focus: nil, zoom: zoom,
          highlight: [:], tint: Kind.notes.tint,
          select: {
            choose($0)
            scale = 1
          },
          boardMode: true, minimap: showMap, jump: jump, tool: input,
          motion: move.map { motion(cards, $0.0, $0.1) }, selectionSet: group
        ) { node in
          tile(node)
        }
        .simultaneousGesture(
          MagnifyGesture().updating($magnification) { value, state, _ in
            state = value.magnification
          }.onEnded { scale = min(2, max(0.25, scale * $0.magnification)) })
        if mode != .pan {
          Text(
            mode == .select
              ? "Drag a box around objects."
              : mode == .draw ? "Draw on the board." : "Drag over ink to erase strokes."
          ).font(.caption)
        } else if multiselect {
          HStack {
            Text("\(group.count) selected")
            Button("All") { group = Set(cards.keys) }
            Button("Clear") { group = [] }
            Spacer()
            Button("Remove", role: .destructive) { remove(group) }.disabled(group.isEmpty)
          }
        } else if connecting != nil {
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
            } else if card.ink == nil && card.image == nil {
              Button("Edit") { draft = CardDraft(id: key, original: card, text: card.text) }
            }
            if card.target != nil {
              Button("Disconnect") {
                var next = card
                next.target = nil
                save(key, next)
              }
            } else if card.ink == nil && cards.count > 1 {
              Button("Connect") { connecting = key }
            }
            Spacer()
            Button("Remove", role: .destructive) {
              save(key, nil)
              selected = nil
            }
          }
        } else {
          Text("Select a card to edit it. Drag its handle to move it.").font(.caption)
        }
      }
    }

    private func drag(_ key: String) -> some Gesture {
      DragGesture(coordinateSpace: .global).updating($move) { event, state, _ in
        state = (key, event.translation)
      }.onEnded { event in
        guard var row = w.item(id), !privacy.locked, !row.trashed, let values = row.board else {
          return
        }
        let shift = motion(values, key, event.translation)
        var moved = values
        for k in shift.keys {
          moved[k]?.x += shift.dx
          moved[k]?.y += shift.dy
        }
        row.board = moved
        w.save(row)
      }
    }

    @ViewBuilder private func tile(_ node: GraphSnapshot.Node) -> some View {
      let key = node.key
      let original = cards[key]
      let active = selected == key || group.contains(key)
      if let path = node.stroke {
        Canvas { context, _ in
          let color = GraphicsContext.Shading.color(inkColor(node.pigment))
          if let samples = node.ink, let pressure = node.pressure {
            for i in samples.indices.dropFirst() {
              let a = samples[i-1], b = samples[i]
              var segment = Path()
              segment.move(to: CGPoint(x:a[0],y:a[1]))
              segment.addLine(to: CGPoint(x:b[0],y:b[1]))
              context.stroke(segment, with: color, style: StrokeStyle(
                lineWidth: InkDynamics.width(node.weight ?? 3, pressure, i-1), lineCap: .round))
            }
          } else {
            context.stroke(path, with: color, style: StrokeStyle(
              lineWidth: node.weight ?? 3, lineCap: .round, lineJoin: .round))
          }
        }
        .contentShape(path.strokedPath(StrokeStyle(lineWidth: max(16, node.weight ?? 3))))
        .overlay {
          if active {
            Rectangle().stroke(Kind.notes.tint, style: StrokeStyle(dash: [4, 3])).allowsHitTesting(
              false)
          }
        }
        .onTapGesture { choose(key) }.gesture(drag(key))
        .accessibilityLabel("Ink stroke").accessibilityAddTraits(.isButton)
      } else {
        VStack(alignment: .leading, spacing: 4) {
          Image(systemName: "line.3.horizontal")
            .frame(maxWidth: .infinity, minHeight: 28).contentShape(Rectangle())
            .foregroundStyle(.secondary).gesture(drag(key))
          if let image = original?.image {
            BoardPhoto(w: w, id: id, key: image)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .contentShape(Rectangle()).onTapGesture { choose(key) }
              .accessibilityLabel(node.title)
          } else {
            Button {
              choose(key)
            } label: {
              Text(node.title).font(zoom < 0.6 ? .title2.bold() : .body)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
          }
        }.padding(12).frame(width: 220, height: 154)
          .background(
            original?.note == nil ? Color.yellow.opacity(0.19) : Kind.notes.tint.opacity(0.16),
            in: .rect(cornerRadius: 12)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 12).stroke(
              active ? Kind.notes.tint : .secondary.opacity(0.25), lineWidth: 2))
      }
    }

    private func motion(_ values: [String: BoardCard], _ key: String, _ delta: CGSize)
      -> BoardMotion
    {
      let keys = group.contains(key) ? group : [key]
      var dx = delta.width / zoom
      var dy = delta.height / zoom
      for k in keys {
        guard let c = values[k] else { continue }
        dx = min(100000 - c.x, max(-c.x, dx))
        dy = min(100000 - c.y, max(-c.y, dy))
      }
      return BoardMotion(keys: keys, dx: dx, dy: dy)
    }

    private func remove(_ keys: Set<String>) {
      guard !keys.isEmpty, !privacy.locked, var row = w.item(id), !row.trashed,
        var values = row.board
      else { return }
      for key in keys { values[key] = nil }
      for (key, card) in values where card.target.map(keys.contains) == true {
        values[key]?.target = nil
      }
      row.board = values.isEmpty ? nil : values
      w.save(row)
      group.subtract(keys)
    }

    private func newCard() -> BoardCard {
      let anchor = selected.flatMap { cards[$0] }
      var card = BoardCard(text: "", x: anchor.map { $0.x + 260 } ?? 300, y: anchor?.y ?? 300)
      if card.x > 100000 { card.x = 300 }
      let existing = cards.values
      while existing.contains(where: { abs($0.x - card.x) < 220 && abs($0.y - card.y) < 154 }) {
        card.y += 190
        if card.y > 100000 {
          card.y = 300
          card.x += 260
        }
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
      let values = cards
      var nodes = [GraphSnapshot.Node]()
      var edges = [GraphSnapshot.Edge]()
      var width: CGFloat = 1600
      var height: CGFloat = 1200
      for key in values.keys.sorted() {
        guard let card = values[key] else { continue }
        if let ink = card.ink {
          let pad = (card.weight ?? 3) / 2 + 2
          let sw = (ink.map { $0[0] }.max() ?? 0) + pad
          let sh = (ink.map { $0[1] }.max() ?? 0) + pad
          nodes.append(
            .init(
              key: key, id: key, title: "Ink", state: "ink", domain: .notes,
              revision: nil, x: card.x, y: card.y, objectWidth: sw, objectHeight: sh,
              weight: card.weight, ink: ink, pigment: card.pigment, pressure: card.pressure))
          width = max(width, card.x + sw + 600)
          height = max(height, card.y + sh + 600)
          continue
        }
        var title = card.text
        if let ref = card.note {
          if let note = w.item(UUID(uuidString: ref)), !note.trashed {
            title = note.name
          } else {
            title = "Unavailable note"
          }
        }
        nodes.append(
          .init(
            key: key, id: key, title: title, state: "linked", domain: .notes,
            revision: nil, x: card.x, y: card.y))
        width = max(width, card.x + 820)
        height = max(height, card.y + 754)
        guard let target = card.target, let end = values[target] else { continue }
        let points = BoardMotion.route(card.x,card.y,end.x,end.y)
        edges.append(
          .init(
            source: key, target: target, kind: "related", context: nil,
            blocking: false, points: points))
      }
      return GraphSnapshot(
        nodes: nodes, edges: edges, conflicts: [], width: width, height: height,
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
            .disabled(
              value.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || value.text.utf8.count > 65536
            )
            .keyboardShortcut(.defaultAction)
        }
      }.padding().frame(minWidth: 280).onAppear { focused = true }
    }
  }
#endif
