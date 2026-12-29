#if NOTES
  import SwiftUI
  import ImageIO
  import UniformTypeIdentifiers
  import PhotosUI

  struct NoteViewMenu: View {
    @ObservedObject var w: Notebook
    var body: some View {
      HaruActionPopover {
        if w.scope != .trash {
          HaruSelect(label: "Layout", selection: w.gallery, options: [
            HaruSelectionOption(id: false, title: "List", systemImage: "list.bullet"),
            HaruSelectionOption(id: true, title: "Gallery", systemImage: "square.grid.2x2"),
          ], expand: true, allowNesting: true) { w.gallery = $0 }
        }
        HaruSelect(label: "Sort notes", selection: w.sort, options: [
          HaruSelectionOption(id: "recent", title: "Recently edited", systemImage: "clock"),
          HaruSelectionOption(id: "oldest", title: "Oldest first", systemImage: "clock.arrow.circlepath"),
          HaruSelectionOption(id: "title", title: "Title", systemImage: "textformat.abc"),
          HaruSelectionOption(id: "manual", title: "Manual", systemImage: "line.3.horizontal"),
        ], expand: true, allowNesting: true) { w.sort = $0 }
        Divider()
        if w.scope != .trash {
          HaruButton("Use as Default for Notes") { w.useViewAsDefault() }
        }
        HaruButton("Reset View to Default") { w.resetView() }
      } label: {
        Label("Display options", systemImage: w.gallery ? "square.grid.2x2" : "list.bullet")
          .labelStyle(.iconOnly)
      }
      .fixedSize()
      .haruTooltip("Display options")
    }
  }

  struct NoteGallery: View {
    @ObservedObject var w: Notebook
    let rows: [Note]
    let open: (UUID) -> Void
    var body: some View {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 138), spacing: 10)], spacing: 10) {
        ForEach(rows) { row in
          NoteGalleryCard(w: w, row: row, open: open)
        }
      }
    }
  }

  struct NoteGalleryCard: View {
    let w: Notebook
    let row: Note
    let open: (UUID) -> Void
    var body: some View {
      Button {
        open(row.id)
      } label: {
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            if row.pinned { Image(systemName: "pin.fill") }
            Text(row.name).font(.headline).lineLimit(2)
          }
          Text(row.listPreview(matching: w.query) ?? "").font(.callout)
            .foregroundStyle(.secondary).lineLimit(4)
          Spacer(minLength: 4)
          Text(row.modified, style: .date).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 140, alignment: .topLeading)
        .padding(10)
        .background(w.selected == row.id ? Kind.notes.tint.opacity(0.16) : HaruColors.secondaryTone(opacity: 0.08),
                    in: RoundedRectangle(cornerRadius: 10))
        .multilineTextAlignment(.leading)
      }
      .buttonStyle(.plain).haruRowHighlight(id: row.id).id(row.id)
      .haruTooltip(row.name)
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
    @GraphState private var multiselect = false
    @GraphState private var draft: CardDraft?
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
        cached = scene()
        group.formIntersection(cards.keys)
        if let key = selected, cards[key] == nil { selected = nil }
      }
      .onChange(of: privacy.locked) {
        if privacy.locked {
          draft = nil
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
            .init($0, title: $0.rawValue.capitalized, icon: $0.icon)
          },
          selection: $mode,
          tint: Kind.notes.tint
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
              group = Set([selected].compactMap { $0 })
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
          motion: (move ?? pendingMove).map { motion(cards, $0.0, $0.1) }, selectionSet: group
        ) { node in
          Group {
            if snapshot.edges.isEmpty && group.isEmpty && !showMap && node.stroke == nil {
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
            HStack(spacing: 8) {
              Text("\(group.count) selected").font(.callout.weight(.semibold))
              HaruButton("Select all") { group = Set(cards.keys) }.buttonStyle(.bordered).controlSize(.small)
              HaruButton("Clear") { group = [] }.buttonStyle(.bordered).controlSize(.small)
              Spacer()
              HaruButton("Remove", role: .destructive) { remove(group) }
                .buttonStyle(.bordered).controlSize(.small).disabled(group.isEmpty)
              HaruButton("Done") { multiselect = false; group = [] }
                .buttonStyle(.borderedProminent).controlSize(.small)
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
                save(key, nil)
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
        var moved = values
        for k in shift.keys {
          moved[k]?.x += shift.dx
          moved[k]?.y += shift.dy
        }
        guard moved != values else { return }
        row.board = moved
        guard row.revision > 0, !w.hasDrafts else { w.save(row); return }
        row.modified = Date()
        row.revision += 1
        let snapshot = row
        if !w.submitDrop(action: "edit details", preview: {
          // Keep a free card on its existing transform until the scene catches up.
          if let pending { pending.wrappedValue = CGSize(width: shift.dx, height: shift.dy) }
          else { pendingMove = (key, event.translation) }
        },
          write: { try Storage.write(snapshot, in: .notes, properties: true, updateLinks: false) },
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
      let keys = group.contains(key) ? group : [key]
      var dx = delta.width / zoom
      var dy = delta.height / zoom
      for k in keys {
        guard let c = values[k] else { continue }
        let bounded = Self.displacement(CGSize(width: dx, height: dy), zoom: 1, x: c.x, y: c.y)
        dx = bounded.width
        dy = bounded.height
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
