#if NOTES
  import SwiftUI
  import ImageIO
  import UniformTypeIdentifiers
  import PhotosUI
  #if os(iOS)
    import PencilKit
    private struct InkDraft: Identifiable {
      let id: String
      let original: BoardCard?
      let drawing: PKDrawing
    }
  #endif

  struct NoteViewMenu: View {
    @ObservedObject var w: Notebook
    private var options: [NativeChoice.Item] {
      var choices = [NativeChoice.Item]()
      if w.scope != .trash {
        let layout = String(localized: "Layout")
        choices.append(.init(title: String(localized: "List"), symbol: "list.bullet",
          checked: !w.gallery, group: layout) { w.gallery = false })
        choices.append(.init(title: String(localized: "Gallery"), symbol: "square.grid.2x2",
          checked: w.gallery, group: layout) { w.gallery = true })
      }
      let sorts = [
        ("recent", String(localized: "Recently edited"), "clock"),
        ("oldest", String(localized: "Oldest first"), "clock.arrow.circlepath"),
        ("title", String(localized: "Title"), "textformat.abc"),
        ("manual", String(localized: "Manual"), "line.3.horizontal")
      ]
      for (id, title, symbol) in sorts {
        choices.append(.init(title: title, symbol: symbol, checked: w.sort == id,
          group: String(localized: "Sort notes")) { w.sort = id })
      }
      if w.scope != .trash {
        choices.append(.init(title: String(localized: "Use as Default for Notes")) { w.useViewAsDefault() })
      }
      choices.append(.init(title: String(localized: "Reset View to Default")) { w.resetView() })
      return choices
    }

    var body: some View {
      NativeChoice(label: String(localized: "Display options"), title: "",
        symbol: w.gallery ? "square.grid.2x2" : "list.bullet", items: options)
        .fixedSize()
        .haruTooltip("Display options")
    }
  }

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
    HaruColors.namedColor(name ?? "") ?? .primary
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
          HaruButton("Retry image") { attempt += 1 }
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

  // A free card only needs a transform on its own tile during a drag.
  // Keep gesture ticks out of the viewport, graph queries and board toolbar.
  private struct MovingTile<Content: View>: View {
    @GestureState private var translation: (String, CGSize)?
    @GraphState private var pending: CGSize?
    let settled: CGSize
    let displacement: (CGSize) -> CGSize
    let content: (GestureState<(String, CGSize)?>, Binding<CGSize?>) -> Content

    var body: some View {
      content($translation, $pending).offset(translation.map { displacement($0.1) } ?? pending ?? settled)
    }
  }

  private final class BoardLayout {
    let boxes: [String: CanvasBox]
    var groups = [String: Set<String>]()
    private var previous: (Set<String>, CanvasAlignment.Targets)?

    init(_ scene: GraphSnapshot, _ cards: [String: BoardCard]) {
      boxes = Dictionary(uniqueKeysWithValues: scene.nodes.map { ($0.key, scene.placement($0)) })
      for (key, card) in cards {
        if let id = card.groupID { groups[id, default: []].insert(key) }
      }
    }

    func targets(excluding keys: Set<String>) -> CanvasAlignment.Targets {
      if let previous, previous.0 == keys { return previous.1 }
      let targets = CanvasAlignment.Targets(boxes.compactMap { keys.contains($0.key) ? nil : $0.value.bounds })
      previous = (keys, targets)
      return targets
    }
  }

  struct NoteBoard: View {
    @ObservedObject var w: Notebook
    let id: UUID
    var embedded = false
    @ObservedObject private var privacy = Privacy.shared
    @Environment(\.dismiss) private var dismiss
    @GraphState private var selected: String?
    @GraphState private var group = Set<String>()
    @GraphState private var mode = BoardMode.pan
    @GraphState private var pigment = "ink"
    @GraphState private var weight: CGFloat = 3
    @GraphState private var choosingPhoto = false
    @GraphState private var importing = false
    @GraphState private var photo: PhotosPickerItem?
    @GraphState private var cached: GraphSnapshot?
    @GraphState private var layout: BoardLayout?
    @GraphState private var snapping = true
    @GraphState private var transform: CanvasDelta?
    @GraphState private var multiselect = false
    @GraphState private var draft: CardDraft?
    #if os(iOS)
      @GraphState private var handwriting: InkDraft?
    #endif
    @GraphState private var scale: CGFloat = 1
    @GestureState private var magnification: CGFloat = 1
    @GraphState private var pendingMove: (String, CGSize)?
    @GestureState private var move: (String, CGSize)?
    @GraphState private var showMap = false
    @GraphState private var findCard = false
    @GraphState private var jump = 0
    @GraphState private var connecting: String?
    @GraphState private var conflict = false

    private var zoom: CGFloat { min(2, max(0.25, scale * magnification)) }
    private var cards: [String: BoardCard] { w.item(id)?.board ?? [:] }

    var body: some View {
      Group {
        if embedded {
          boardContent
        } else {
          NavigationStack {
            boardContent.navigationTitle("Whiteboard")
              .toolbar { HaruButton("Done") { dismiss() } }
          }
        }
      }
      .onChange(of: w.items, initial: true) {
        let snapshot = scene()
        cached = snapshot
        layout = BoardLayout(snapshot, cards)
        transform = nil
        group.formIntersection(cards.keys)
        if let key = selected, cards[key] == nil { selected = nil }
      }
      .onChange(of: privacy.locked) {
        if privacy.locked {
          draft = nil
          #if os(iOS)
            handwriting = nil
          #endif
          if !embedded { dismiss() }
        }
      }
      #if os(macOS)
        .frame(minWidth: embedded ? 0 : 620, idealWidth: 900, minHeight: embedded ? 0 : 440, idealHeight: 640)
      #endif
    }

    private var boardContent: some View {
      VStack(spacing: 10) {
        if !privacy.locked, let row = w.item(id), !row.trashed {
          controls
          if let error = w.error { Text(error).font(.caption).foregroundStyle(HaruColors.validationError) }
          if cards.isEmpty && mode != .draw {
            ContentUnavailableView {
              Label("Empty whiteboard", systemImage: "square.on.square")
            } description: {
              Text("Add a card, pin another note, or switch to Draw to sketch freely.")
            } actions: {
              HaruButton("Add card", systemImage: "plus") {
                draft = CardDraft(id: UUID().uuidString, original: nil, text: "")
              }
              .buttonStyle(.borderedProminent)
            }
          } else {
            board
          }
        }
      }
      .padding()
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
          }.haruTooltipHost()
        }
      }
      #if os(iOS)
        .fullScreenCover(item: $handwriting) { value in
          if !privacy.locked {
            HandwritingEditor(drawing: value.drawing) { drawing, preview in
              guard !privacy.locked, let row = w.item(id), !row.trashed,
                    cards[value.id] == value.original else {
                throw CocoaError(.fileWriteFileExists)
              }
              let source = drawing.dataRepresentation()
              guard source.count <= 32 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
              var card = value.original ?? newCard()
              card.text = String(localized: "Sketch")
              card.drawing = String(try w.stageFile(source, for: id).dropFirst("haru-file:".count))
              card.image = String(try w.stageFile(preview, for: id).dropFirst("haru-file:".count))
              save(value.id, card)
              guard w.error == nil, cards[value.id] == card else { throw CocoaError(.fileWriteUnknown) }
              mode = .pan
              group = []
              multiselect = false
              selected = value.id
            }
          }
        }
      #endif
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
        }.haruTooltipHost()
      }
      .alert("The board changed. Try again.", isPresented: $conflict) {}
      .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .images, preferredItemEncoding: .current)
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
      HStack(spacing: 8) {
        // Creation controls
        Button {
          draft = CardDraft(id: UUID().uuidString, original: nil, text: "")
        } label: {
          Label("Card", systemImage: "plus")
            .font(.callout.weight(.medium))
            .foregroundStyle(Kind.notes.tint)
            .haruToolPill(tint: Kind.notes.tint)
        }
        .buttonStyle(.plain)
        .haruTooltip(String(localized: "Add text card"))

        HaruActionPopover {
          #if os(iOS)
            HaruButton("Sketch", systemImage: "pencil.tip") {
              handwriting = InkDraft(id: UUID().uuidString, original: nil, drawing: PKDrawing())
            }
          #endif
          HaruButton("Photo Library", systemImage: "photo.on.rectangle") { choosingPhoto = true }
          HaruButton("Choose file…", systemImage: "folder") { importing = true }
        } label: {
          Label("Image", systemImage: "photo").font(.callout).haruToolPill()
        }
        .haruTooltip(String(localized: "Image")).fixedSize()

        HaruActionPopover {
          ForEach(w.items.filter { !$0.trashed && $0.id != id }) { note in
            HaruButton(verbatim: note.name) {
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
          Label("Pin note", systemImage: "pin").font(.callout).haruToolPill()
        }
        .haruTooltip(String(localized: "Pin note")).fixedSize()

        Spacer(minLength: 8)

        // Canvas mode tabs
        HaruSegmentedTabs(
          items: BoardMode.allCases.map {
            .init($0, title: $0.rawValue.capitalized)
          },
          selection: $mode
        )
        .onChange(of: mode) {
          connecting = nil
          if mode != .pan {
            multiselect = false
            selected = nil
            group = []
          }
        }

        if mode == .draw {
          HaruActionPopover {
            Text("Color").font(.caption)
            HaruSelect(
              label: "Color", selection: pigment,
              options: ["ink", "blue", "red", "green"].map {
                .init(id: $0, title: $0.capitalized, color: inkColor($0))
              }, expand: true, allowNesting: true
            ) { pigment = $0 }
            Text("Width").font(.caption)
            HaruSegmentedControl(
              segments: [2, 3, 6, 12].map { .init(CGFloat($0), title: "\($0) pt") },
              selection: $weight, expand: true
            )
          } label: {
            HStack(spacing: 4) {
              Image(systemName: "circle.fill").foregroundStyle(inkColor(pigment))
              Text("\(Int(weight))pt").font(.caption.monospacedDigit())
            }
            .haruToolPill()
          }
          .haruTooltip(String(localized: "Pen color and width"))
          .accessibilityLabel("Pen color and width")
          .fixedSize()
        } else if mode == .pan {
          Button {
            multiselect.toggle()
            if multiselect {
              group = selectionKeys
              selected = nil
              connecting = nil
            } else {
              group = []
            }
          } label: {
            Image(systemName: multiselect ? "checkmark.circle.fill" : "checkmark.circle")
              .foregroundStyle(multiselect ? Kind.notes.tint : .secondary)
              .haruToolPill(active: multiselect, tint: Kind.notes.tint)
          }
          .buttonStyle(.plain)
          .haruTooltip(String(localized: "Select multiple"))
        }

        Spacer(minLength: 8)

        // History + Zoom controls
        HStack(spacing: 4) {
          Button {
            w.reverseChange()
          } label: {
            Image(systemName: "arrow.uturn.backward").haruToolPill()
          }
          .buttonStyle(.plain).haruTooltip(String(localized: "Undo"))
          .disabled(w.actionName == nil || w.hasDrafts)

          Button {
            w.reverseChange(redo: true)
          } label: {
            Image(systemName: "arrow.uturn.forward").haruToolPill()
          }
          .buttonStyle(.plain).haruTooltip(String(localized: "Redo"))
          .disabled(w.redoName == nil || w.hasDrafts)

          Button {
            scale = max(0.25, scale / 1.25)
          } label: {
            Image(systemName: "minus.magnifyingglass").haruToolPill()
          }
          .buttonStyle(.plain).haruTooltip(String(localized: "Zoom out"))

          HaruActionPopover {
            HaruButton("Actual size (100%)") { scale = 1 }
            HaruButton("Find on board", systemImage: "magnifyingglass") { findCard = true }
            Divider()
            Toggle("Snap and show guides", isOn: $snapping)
            Toggle("Minimap", isOn: $showMap)
            HaruButton("Zoom to selection") { scale = 1; jump += 1 }.disabled(selected == nil)
          } label: {
            Text("\(Int(zoom * 100))%").font(.caption.monospacedDigit()).haruToolPill()
          }
          .haruTooltip(String(localized: "\(Int(zoom * 100))%")).fixedSize()

          Button {
            scale = min(2, scale * 1.25)
          } label: {
            Image(systemName: "plus.magnifyingglass").haruToolPill()
          }
          .buttonStyle(.plain).haruTooltip(String(localized: "Zoom in"))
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
          group = expanded(hits)
          multiselect = true
        case .pan: break
        }
      }
    }

    private func choose(_ key: String) {
      if multiselect {
        let members = expanded([key])
        if group.contains(key) { group.subtract(members) } else { group.formUnion(members) }
        return
      }
      if let source = connecting, source != key, var card = cards[source], cards[key]?.ink == nil {
        card.target = key
        save(source, card)
        connecting = nil
      }
      selected = key
    }

    private func expanded(_ keys: Set<String>) -> Set<String> {
      var result = keys
      var seen = Set<String>()
      let values = cards
      for key in keys {
        if let id = values[key]?.groupID, seen.insert(id).inserted,
           let members = layout?.groups[id] { result.formUnion(members) }
      }
      return result
    }

    private var selectionKeys: Set<String> {
      if multiselect { return group }
      return selected.map { expanded([$0]) } ?? []
    }

    private func updateSelection(_ keys: Set<String>, delta: CanvasDelta? = nil, groupID: String? = nil) {
      guard !privacy.locked, var row = w.item(id), !row.trashed, var values = row.board,
            let layout, !keys.isEmpty else { return }
      for key in keys {
        guard var card = values[key], let box = layout.boxes[key] else { return }
        if let delta {
          let next = box.applying(delta)
          guard (0...100000).contains(next.rect.minX), (0...100000).contains(next.rect.minY) else {
            w.error = "Move the selection farther from the board edge first."
            return
          }
          card.x = next.rect.minX
          card.y = next.rect.minY
          card.scale = min(10, max(0.1, next.scale))
          card.rotation = next.angle
        } else {
          card.groupID = groupID
        }
        values[key] = card
      }
      row.board = values
      w.save(row)
    }

    private func handles(_ camera: CanvasCamera) -> CanvasHandles? {
      guard mode == .pan, connecting == nil, move == nil, pendingMove == nil,
            let layout else { return nil }
      let keys = selectionKeys
      guard !keys.isEmpty else { return nil }
      return CanvasHandles(camera: camera, boxes: keys.compactMap { layout.boxes[$0] },
        snap: snapping, preview: $transform) { delta in updateSelection(keys, delta: delta) }
    }

    private var projection: BoardMotion? {
      if let transform { return BoardMotion(keys: selectionKeys, dx: 0, dy: 0, delta: transform) }
      return (move ?? pendingMove).map { motion(cards, $0.0, $0.1) }
    }

    private var board: some View {
      let needsRefresh = selected.map { layout?.boxes[$0] == nil } ?? false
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
          motion: projection, selectionSet: selectionKeys, handles: handles
        ) { node in
          Group {
            if !snapping && snapshot.edges.isEmpty && group.isEmpty && !showMap && node.stroke == nil
                && node.scale == nil && node.rotation == nil && cards[node.key]?.groupID == nil {
              let card = cards[node.key]
              let x = card?.x ?? node.x, y = card?.y ?? node.y
              let scale = zoom
              MovingTile(settled: CGSize(width: x - node.x, height: y - node.y), displacement: { delta in
                // Free tiles need neither a group lookup nor a graph query per sample.
                Self.displacement(delta, zoom: scale, x: x, y: y)
              }) { state, pending in tile(node, state: state, pending: pending) }
            } else {
              tile(node, state: $move)
            }
          }
        }
        .simultaneousGesture(
          MagnifyGesture().updating($magnification) { value, state, _ in
            state = value.magnification
          }.onEnded { scale = min(2, max(0.25, scale * $0.magnification)) })
        Group {
          if mode != .pan {
            HStack {
              Image(systemName: mode.icon).foregroundStyle(Kind.notes.tint)
              Text(
                mode == .select
                  ? "Drag a box around objects to select them."
                  : mode == .draw ? "Draw freely on the canvas." : "Drag over ink strokes to erase."
              ).font(.callout).foregroundStyle(.secondary)
              Spacer()
              HaruButton("Done") { mode = .pan }.buttonStyle(.bordered).controlSize(.small)
            }
          } else if multiselect {
            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 8) {
              Text("\(group.count) selected").font(.callout.weight(.semibold))
              HaruButton("Group") { updateSelection(group, groupID: UUID().uuidString) }
                .disabled(group.count < 2)
              if group.contains(where: { cards[$0]?.groupID != nil }) {
                HaruButton("Ungroup") { updateSelection(group) }
              }
              HaruButton("Select all") { group = Set(cards.keys) }.buttonStyle(.bordered).controlSize(.small)
              HaruButton("Clear") { group = [] }.buttonStyle(.bordered).controlSize(.small)
              Spacer()
              HaruButton("Remove", role: .destructive) { remove(group) }
                .buttonStyle(.bordered).controlSize(.small).disabled(group.isEmpty)
              HaruButton("Done") { multiselect = false; group = [] }
                .buttonStyle(.borderedProminent).controlSize(.small)
              }.fixedSize()
            }
          } else if connecting != nil {
            HStack {
              Label("Click a destination card to connect.", systemImage: "arrow.right.circle")
                .font(.callout).foregroundStyle(Kind.notes.tint)
              Spacer()
              HaruButton("Cancel") { connecting = nil }.buttonStyle(.bordered).controlSize(.small)
            }
          } else if let key = selected, let card = cards[key] {
            HStack(spacing: 8) {
              if card.groupID != nil {
                HaruButton("Ungroup") { updateSelection(selectionKeys) }
              }
              if let note = card.note {
                HaruButton("Open note", systemImage: "arrow.up.right") {
                  if let row = w.item(UUID(uuidString: note)), !row.trashed {
                    if !embedded { dismiss() }
                    w.reveal(row)
                  }
                }.buttonStyle(.borderedProminent).controlSize(.small)
              } else if card.ink == nil && card.image == nil {
                HaruButton("Edit", systemImage: "pencil") {
                  draft = CardDraft(id: key, original: card, text: card.text)
                }.buttonStyle(.borderedProminent).controlSize(.small)
              }
              #if os(iOS)
                if let source = card.drawing {
                  HaruButton("Edit", systemImage: "pencil.tip") {
                    do {
                      let bytes = try w.file(source, for: id)
                      let drawing = try PKDrawing(data: bytes)
                      guard drawing.requiredContentVersion.rawValue <= PKContentVersion.version2.rawValue
                      else { throw CocoaError(.fileReadUnsupportedScheme) }
                      handwriting = InkDraft(id: key, original: card, drawing: drawing)
                    } catch { w.error = error.localizedDescription }
                  }.buttonStyle(.borderedProminent).controlSize(.small)
                }
              #endif
              if card.target != nil {
                HaruButton("Disconnect", systemImage: "link.badge.minus") {
                  var next = card
                  next.target = nil
                  save(key, next)
                }.buttonStyle(.bordered).controlSize(.small)
              } else if card.ink == nil && cards.count > 1 {
                HaruButton("Connect", systemImage: "link.badge.plus") { connecting = key }
                  .buttonStyle(.bordered).controlSize(.small)
              }
              Spacer()
              HaruButton("Remove", systemImage: "trash", role: .destructive) {
                if card.groupID != nil { remove(selectionKeys) } else { save(key, nil) }
                selected = nil
              }.buttonStyle(.bordered).controlSize(.small)
            }
          } else {
            HStack {
              Text("Click a card to select, double-click to edit, or drag its top bar to move.")
                .font(.caption).foregroundStyle(.secondary)
              Spacer()
            }
          }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Paper(sidebar: true), in: .rect(cornerRadius: 10))
        .overlay(
          RoundedRectangle(cornerRadius: 10).stroke(HaruColors.primaryTone(opacity: 0.08), lineWidth: 1)
        )
      }
    }

    private func drag(_ key: String, state: GestureState<(String, CGSize)?>,
      pending: Binding<CGSize?>?) -> some Gesture {
      DragGesture(coordinateSpace: .global).updating(state) { event, state, transaction in
        transaction.isContinuous = true
        #if os(iOS)
          // Filter sub-point finger jitter in the preview. Save the exact lift position.
          if pending != nil {
            state = (key, CGSize(width: event.translation.width.rounded(), height: event.translation.height.rounded()))
            return
          }
        #endif
        state = (key, event.translation)
      }.onEnded { event in
        guard var row = w.item(id), !privacy.locked, !row.trashed, let values = row.board else {
          return
        }
        let shift = motion(values, key, event.translation)
        guard shift.dx != 0 || shift.dy != 0 else { return }
        var positions = [String: [CGFloat]]()
        for k in shift.keys {
          guard let card = values[k] else { continue }
          positions[k] = [card.x + shift.dx, card.y + shift.dy]
        }
        guard !positions.isEmpty else { return }
        guard row.revision > 0, !w.hasDrafts else {
          for (key, point) in positions {
            row.board?[key]?.x = point[0]
            row.board?[key]?.y = point[1]
          }
          w.save(row)
          return
        }
        let edit = Storage.BoardEdit(positions: positions)
        let noteID = row.id, revision = row.revision, modified = Date()
        if !w.submitDrop(action: "edit details", preview: {
          // Keep a free card on its existing transform until the scene catches up.
          if let pending { pending.wrappedValue = CGSize(width: shift.dx, height: shift.dy) }
          else { pendingMove = (key, event.translation) }
        },
          write: { try Storage.editBoard(noteID, revision: revision, edit: edit, modified: modified) },
          finish: { _ in
            if let pending { pending.wrappedValue = nil }
            else { pendingMove = nil }
          }) {
          conflict = true
        }
      }
    }

    @ViewBuilder private func tile(_ node: GraphSnapshot.Node, state: GestureState<(String, CGSize)?>,
      pending: Binding<CGSize?>? = nil) -> some View {
      let key = node.key
      let original = cards[key]
      let active = selectionKeys.contains(key)
      if let path = node.stroke {
        NativeDrawing { context, _, _ in CanvasPaint.ink(node, in: context) }
        .contentShape(path.strokedPath(StrokeStyle(lineWidth: max(16, node.weight ?? 3))))
        .overlay {
          if active {
            Rectangle().stroke(Kind.notes.tint, style: StrokeStyle(dash: [4, 3])).allowsHitTesting(
              false)
          }
        }
        .onTapGesture { choose(key) }.gesture(drag(key, state: state, pending: pending))
        .accessibilityLabel("Ink stroke").accessibilityAddTraits(.isButton)
      } else {
        VStack(alignment: .leading, spacing: 4) {
          Image(systemName: "line.3.horizontal")
            .frame(maxWidth: .infinity, minHeight: 28).contentShape(Rectangle())
            .foregroundStyle(.secondary).gesture(drag(key, state: state, pending: pending))
          if let image = original?.image {
            BoardPhoto(w: w, id: id, key: image)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .contentShape(Rectangle()).onTapGesture { choose(key) }
              .accessibilityLabel(node.title)
          } else {
            Text(node.title).font(zoom < 0.6 ? .title2.bold() : .body)
              .multilineTextAlignment(.leading)
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
              .contentShape(Rectangle())
              .onTapGesture(count: 2) {
                if let note = original?.note,
                  let row = w.item(UUID(uuidString: note)), !row.trashed
                {
                  if !embedded { dismiss() }
                  w.reveal(row)
                } else if let card = original, card.ink == nil, card.image == nil {
                  draft = CardDraft(id: key, original: card, text: card.text)
                }
              }
              .onTapGesture {
                choose(key)
              }
          }
        }.padding(12).frame(width: 220, height: 154)
          .background(
            (original?.note == nil
              ? (HaruColors.namedColor("yellow") ?? .secondary).opacity(0.18)
              : Kind.notes.tint.opacity(0.14)),
            in: .rect(cornerRadius: 12)
          )
          .shadow(color: HaruColors.blackOverlay(opacity: active ? 0.14 : 0.06), radius: active ? 6 : 3, y: 2)
          .overlay(
            RoundedRectangle(cornerRadius: 12).stroke(
              active ? Kind.notes.tint : HaruColors.secondaryTone(opacity: 0.22), lineWidth: active ? 2 : 1))
      }
    }

    private static func displacement(_ delta: CGSize, zoom: CGFloat, x: CGFloat, y: CGFloat) -> CGSize {
      CGSize(width: min(100000 - x, max(-x, delta.width / zoom)),
        height: min(100000 - y, max(-y, delta.height / zoom)))
    }

    private func motion(_ values: [String: BoardCard], _ key: String, _ delta: CGSize)
      -> BoardMotion
    {
      let keys = group.contains(key) ? group : expanded([key])
      var dx = delta.width / zoom
      var dy = delta.height / zoom
      var guides: CanvasAlignment?
      if snapping, let layout, delta != .zero {
        let bounds = keys.reduce(CGRect.null) { $0.union(layout.boxes[$1]?.bounds ?? .null) }
        if !bounds.isNull {
          let match = layout.targets(excluding: keys).align(bounds, dx: dx, dy: dy, zoom: zoom)
          guides = match
          dx = match.dx
          dy = match.dy
        }
      }
      for k in keys {
        guard let c = values[k] else { continue }
        let bounded = Self.displacement(CGSize(width: dx, height: dy), zoom: 1, x: c.x, y: c.y)
        dx = bounded.width
        dy = bounded.height
      }
      return BoardMotion(keys: keys, dx: dx, dy: dy,
                         guideX: guides?.dx == dx ? guides?.guideX : nil,
                         guideY: guides?.dy == dy ? guides?.guideY : nil)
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
      let document = CanvasDocument.whiteboard(id: id, cards: values)
      nodes.reserveCapacity(values.count)
      var links = [(String, String)]()
      for element in document.elements {
        let key = element.id
        let x = element.x, y = element.y
        let title: String
        switch element.content {
        case .connector(let source, let target):
          if values[source]?.ink == nil { links.append((source, target)) }
          continue
        case .ink(let ink, let pressure, let weight, let pigment, _, _):
          nodes.append(.init(key: key, id: key, title: "Ink", state: "ink", domain: .notes,
            revision: nil, x: x, y: y, objectWidth: element.width, objectHeight: element.height,
            weight: weight, ink: ink, pigment: pigment, pressure: pressure,
            scale: element.scale, rotation: element.rotation))
          width = max(width, x + element.width + 600)
          height = max(height, y + element.height + 600)
          continue
        case .reference(let ref, _):
          if let note = w.item(UUID(uuidString: ref)), !note.trashed {
            title = note.name
          } else {
            title = "Unavailable note"
          }
        case .text(let value), .image(_, _, let value):
          title = value
        case .shape:
          continue // The legacy Notes adapter never emits sketch shapes.
        }
        nodes.append(.init(key: key, id: key, title: title, state: "linked", domain: .notes,
                           revision: nil, x: x, y: y, scale: element.scale, rotation: element.rotation))
        width = max(width, x + element.width + 600)
        height = max(height, y + element.height + 600)
      }
      var placements = [String: CanvasBox]()
      for node in nodes {
        let box = CanvasBox(rect: CGRect(x: node.x, y: node.y, width: node.objectWidth ?? 220,
          height: node.objectHeight ?? 154), scale: node.scale ?? 1, angle: node.rotation ?? 0)
        width = max(width, box.bounds.maxX + 600)
        height = max(height, box.bounds.maxY + 600)
        if !links.isEmpty { placements[node.key] = box }
      }
      for (source, target) in links {
        guard let a = placements[source], let b = placements[target] else { continue }
        edges.append(.init(source: source, target: target, kind: "related", context: nil,
          blocking: false, points: BoardMotion.route(a, b)))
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
      VStack(spacing: 10) {
        HaruTextArea(
          title: "Card text",
          text: $value.text,
          placeholder: "Write card text…",
          variant: .subtle,
          minHeight: 140
        )
        if changed {
          HaruFieldMessage(validation: .warning("Card changed elsewhere. Copy your text before closing."))
        }
        HStack {
          HaruButton("Cancel") { dismiss() }
            .buttonStyle(.haru(.secondary, scale: .compact))
          Spacer()
          HaruButton("Save") { changed = !commit(value.text) }
            .buttonStyle(.haru(.primary, scale: .compact))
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
