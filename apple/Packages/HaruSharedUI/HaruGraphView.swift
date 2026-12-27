import SwiftUI

typealias GraphState<Value> = SwiftUI.State<Value>

struct GraphSheet: View {
  @ObservedObject var w: AppModel
  let focus: UUID
  let projection: GraphProjection
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    NavigationStack {
      HaruGraphView(w: w, projection: projection, focus: focus)
        .padding().navigationTitle("Connections")
        .toolbar { Button("Done") { dismiss() } }
    }
    #if os(macOS)
      .frame(minWidth: 640, idealWidth: 940, minHeight: 440, idealHeight: 620)
    #endif
  }
}

private struct GraphOptions: Equatable {
  var projection: GraphProjection
  var focus: String?
  var depth = 2
  var direction = "both"
  var hideCompleted = false
  var localOnly = false
  var relation = ""
  var generation = 0
  var orientation = "auto"
  var project = ""
}

struct HaruGraphView: View {
  @ObservedObject var w: AppModel
  @ObservedObject private var privacy = Privacy.shared
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  @Environment(\.horizontalSizeClass) private var sizeClass
  @GraphState private var options: GraphOptions
  @GraphState private var graph: GraphSnapshot?
  @GraphState private var selected: String?
  @GraphState private var message: String?
  @GraphState private var scale: CGFloat = 1
  @GestureState private var magnification: CGFloat = 1
  @GraphState private var critical = false
  @GraphState private var target: String?
  @GraphState private var showingList = false
  @GraphState private var requiring: String?
  @GraphState private var navigator = false
  @GraphState private var minimap = false
  @GraphState private var jump = 0
  @GraphState private var fitted = false
  @GraphState private var canvasSize = CGSize.zero
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.dynamicTypeSize) private var typeSize

  init(w: AppModel, projection: GraphProjection, focus: UUID? = nil) {
    self.w = w
    _options = SwiftUI.State(
      initialValue: GraphOptions(projection: projection, focus: focus?.uuidString))
  }

  private var focusKey: String? { options.focus.map { w.kind.rawValue + "/" + $0 } }
  private var baseScale: CGFloat {
    guard fitted, let graph, canvasSize.width > 0, canvasSize.height > 0 else { return scale }
    return min(1, canvasSize.width / max(1, graph.width), canvasSize.height / max(1, graph.height))
  }
  private var zoom: CGFloat { min(2, max(0.0001, baseScale * magnification)) }
  private func setZoom(_ value: CGFloat) {
    scale = min(2, max(0.0001, value))
    fitted = false
  }
  private func locate(_ key: String) {
    selected = key
    showingList = false
    setZoom(1)
    jump += 1
  }
  private var layered: Bool { options.projection == .dependencies }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if !privacy.locked {
        controls
        if let message {
          HStack {
            if options.focus != nil { Button("Overview") { options.focus = nil } }
            Text(message).font(.callout).foregroundStyle(.orange)
            Spacer()
            Button("Retry") { options.generation += 1 }
          }
        }
        if let graph {
          if graph.truncated {
            Text("Showing 500 items. Focus on one to see its neighbors.").font(.caption)
          }
          if !graph.conflicts.isEmpty { conflictMenu(graph) }
          if graph.nodes.isEmpty {
            ContentUnavailableView(
              "No matching items", systemImage: "point.3.connected.trianglepath.dotted",
              description: Text("Change the filters or choose a different task."))
          } else {
            summary(graph)
            if showingList {
              List(graph.nodes, id: \.key) { node in
                Button {
                  selected = node.key
                } label: {
                  Label(node.title, systemImage: symbol(node))
                }
                .accessibilityValue([node.domain.rawValue, node.state].filter { !$0.isEmpty }.joined(separator: ", "))
                .accessibilityAddTraits(selected == node.key ? .isSelected : [])
              }
            } else {
              GraphViewport(
                graph: graph, selection: selected, focus: focusKey, zoom: zoom,
                highlight: critical
                  ? Dictionary(
                    uniqueKeysWithValues: zip(graph.criticalPath, graph.criticalPath.dropFirst()))
                  : [:], tint: w.kind.tint, select: locate, minimap: minimap, jump: jump
              ) { node in card(node) }
              .onGeometryChange(for: CGSize.self) { $0.size } action: { canvasSize = $0 }
              .simultaneousGesture(
                MagnifyGesture().updating($magnification) { value, state, _ in
                  state = value.magnification
                }.onEnded { setZoom(baseScale * $0.magnification) })
            }
            if let node = graph.nodes.first(where: { $0.key == selected }) {
              inspector(node, graph)
            } else if layered {
              Text("Select a task to explore it. Drag a prerequisite onto the task it blocks.")
                .font(.caption).foregroundStyle(.secondary)
            }
          }
        } else if message == nil {
          ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .onChange(of: voiceOver || typeSize.isAccessibilitySize, initial: true) {
      if voiceOver || typeSize.isAccessibilitySize { showingList = true }
    }
    .sheet(isPresented: $navigator) {
      if !privacy.locked, let graph {
        #if TASKS
          if let requiring, let target = graph.nodes.first(where: { $0.key == requiring }) {
            GraphNavigator(graph: graph, title: "Choose prerequisite", accepts: { candidate in
              candidate.key != requiring && candidate.domain == .tasks && candidate.revision != nil
                && candidate.ref != nil && !graph.edges.contains {
                  $0.kind == "blocks" && $0.source == candidate.key && $0.target == requiring
                }
            }) { source in
              _ = change(target, "require", source.id)
            }
          } else {
            GraphNavigator(graph: graph) { node in locate(node.key) }
          }
        #else
          GraphNavigator(graph: graph) { node in locate(node.key) }
        #endif
      }
    }
    .task(id: options) { await load() }
    .onChange(of: w.items) { options.generation += 1 }
    .onChange(of: w.catalog.records) { options.generation += 1 }
    .onChange(of: sizeClass) { options.generation += 1 }
    .onChange(of: privacy.locked) {
      if privacy.locked {
        graph = nil
        dismiss()
      }
    }
  }

  private func load() async {
    guard !privacy.locked else { return }
    do {
      var request = try Storage.Request(w.kind, "graph")
      request.projection = options.projection
      request.focus = options.focus
      request.depth = options.depth
      request.direction = options.direction
      request.flow = options.orientation == "auto"
        ? (sizeClass == .compact ? "vertical" : "horizontal") : options.orientation
      request.hideCompleted = options.hideCompleted
      if options.localOnly { request.domains = [w.kind.rawValue] }
      if !options.relation.isEmpty { request.relations = [options.relation] }
      #if TASKS
        if options.focus == nil {
          if options.project.isEmpty { request.ids = w.visible.map { $0.id.uuidString } }
          else { request.projectID = options.project }
        }
      #endif
      let next = try await GraphReader.shared.read(request)
      guard !Task.isCancelled, !privacy.locked else { return }
      graph = next
      if !next.nodes.contains(where: { $0.key == selected }) { selected = focusKey }
      if next.criticalMinutes == nil { critical = false }
      message = nil
    } catch {
      guard !Task.isCancelled else { return }
      graph = nil
      message = error.localizedDescription
    }
  }

  private var controls: some View {
    HStack {
      #if TASKS
        Picker("Connections", selection: $options.projection) {
          ForEach(GraphProjection.allCases, id: \.self) { p in Text(p.rawValue.capitalized).tag(p) }
        }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 370)
          .onChange(of: options.projection) {
            options.relation = ""
            critical = false
          }
      #else
        Text("Backlinks").font(.headline)
      #endif
      Spacer()
      Button("Find in graph", systemImage: "magnifyingglass") { requiring = nil; navigator = true }
        .labelStyle(.iconOnly).disabled(graph == nil)
      Menu {
        if !showingList {
          Button("Fit graph", systemImage: "arrow.up.left.and.arrow.down.right") { fitted = true }
          if let selected {
            Button("Zoom to selection", systemImage: "scope") { locate(selected) }
          }
          Toggle("Minimap", isOn: $minimap)
        }
        #if TASKS
        if layered {
          Picker("Layout", selection: $options.orientation) {
            Text("Automatic").tag("auto")
            Text("Left to right").tag("horizontal")
            Text("Top to bottom").tag("vertical")
          }
        }
        Picker("Project", selection: $options.project) {
          Text("Current task list").tag("")
          ForEach(w.catalog.groups(.project)) { project in Text(project.name).tag(project.id) }
        }.onChange(of: options.project) { options.focus = nil; selected = nil }
        #endif
        Picker("Direction", selection: $options.direction) {
          Text("Both directions").tag("both")
          Text(layered ? "Prerequisites" : "Incoming").tag("incoming")
          Text(layered ? "Dependents" : "Outgoing").tag("outgoing")
        }
        Picker("Depth", selection: $options.depth) {
          ForEach(Array(0...12), id: \.self) { Text("\($0) steps").tag($0) }
        }
        if !layered {
          Toggle("Only this app", isOn: $options.localOnly)
          Picker("Relationship", selection: $options.relation) {
            Text("Every relationship").tag("")
            Text("References").tag("references")
            Text("Related").tag("related")
            Text("Derived from").tag("derivedFrom")
            if options.projection == .all {
              Text("Blocks").tag("blocks")
              Text("Parent of").tag("parentOf")
              Text("Duplicate of").tag("duplicateOf")
            }
          }
        }
        #if TASKS
          Toggle("Hide completed", isOn: $options.hideCompleted)
        #endif
        Toggle("List view", isOn: $showingList)
        Button("Refresh", systemImage: "arrow.clockwise") { options.generation += 1 }
      } label: {
        Label("Graph options", systemImage: "line.3.horizontal.decrease.circle").labelStyle(
          .iconOnly)
      }
    }
  }

  private func summary(_ g: GraphSnapshot) -> some View {
    HStack {
      if options.focus != nil {
        Button("Overview", systemImage: "arrow.uturn.backward") {
          options.focus = nil
          selected = nil
        }
      }
      Text(layered ? "\(g.ready.count) ready · \(g.nodes.count) total" : "\(g.edges.count) links")
        .font(.caption).foregroundStyle(.secondary)
      if let minutes = g.criticalMinutes {
        Button("\(minutes) min") { critical.toggle() }
          .help("Highlight critical path").accessibilityLabel("Critical path, \(minutes) minutes")
          .foregroundStyle(critical ? Color.accentColor : .secondary)
      }
      Spacer()
      if !showingList {
        Button("Zoom out", systemImage: "minus.magnifyingglass") { setZoom(zoom / 1.2) }
          .labelStyle(.iconOnly).keyboardShortcut("-")
        Button(zoom < 0.01 ? "<1%" : "\(Int(zoom*100))%") { setZoom(1) }.monospacedDigit().keyboardShortcut("0")
        Button("Zoom in", systemImage: "plus.magnifyingglass") { setZoom(zoom * 1.2) }
          .labelStyle(.iconOnly).keyboardShortcut("=")
      }
    }.buttonStyle(.borderless)
  }

  private func symbol(_ n: GraphSnapshot.Node) -> String {
    switch n.state {
    case "blocked": return "lock"
    case "completed": return "checkmark.circle.fill"
    case "canceled": return "xmark.circle"
    case "inProgress": return "circle.lefthalf.filled"
    case "unavailable": return "questionmark.circle"
    case "project": return "folder"
    case "linked": return n.domain == .journal ? "book" : "doc.text"
    default: return "circle"
    }
  }

  @ViewBuilder private func card(_ node: GraphSnapshot.Node) -> some View {
    let active = selected == node.key || target == node.key
    let color = node.state == "blocked" ? Kind.journal.tint : node.domain.tint
    let card = Button {
      selected = node.key
    } label: {
      VStack(alignment: .leading, spacing: 5) {
        Label(
          node.state == "linked"
            ? node.domain.rawValue
            : node.state == "inProgress" ? "In progress" : node.state.capitalized,
          systemImage: symbol(node)
        ).font(.caption.weight(.medium)).foregroundStyle(color)
        Text(node.title).font(.callout.weight(.medium)).lineLimit(2).multilineTextAlignment(
          .leading
        )
        .strikethrough(node.state == "completed")
      }.padding(.horizontal, 12).frame(
        maxWidth: .infinity, maxHeight: .infinity, alignment: .leading
      )
      .background(Paper().clipShape(.rect(cornerRadius: 11)))
      .overlay(
        RoundedRectangle(cornerRadius: 11).stroke(
          active ? node.domain.tint : .secondary.opacity(0.25), lineWidth: active ? 2 : 1)
      )
      .contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
      .contextMenu { actions(node) }
    #if TASKS
      if layered, let ref = node.ref, node.revision != nil {
        card.draggable(ref.address)
          .dropDestination(for: String.self) { items, _ in
            guard items.count == 1, let source = EntityRef.parse(items[0]), source.domain == .tasks,
              source != ref, let task = w.item(source.id), !task.trashed
            else { return false }
            return change(node, "require", source.id.uuidString)
          } isTargeted: { hovering in
            target = hovering ? node.key : nil
          }
      } else {
        card
      }
    #else
      card
    #endif
  }

  private func inspector(_ n: GraphSnapshot.Node, _ g: GraphSnapshot) -> some View {
    let edges = g.edges.filter { $0.source == n.key || $0.target == n.key }
    return VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(n.title).font(.headline).lineLimit(1)
        Spacer()
        actions(n)
      }
      if !edges.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 14) {
            ForEach(edges.indices, id: \.self) { i in
              let edge = edges[i]
              let incoming = edge.target == n.key
              let other = incoming ? edge.source : edge.target
              if let peer = g.nodes.first(where: { $0.key == other }) {
                VStack(alignment: .leading) {
                  Button {
                    selected = peer.key
                  } label: {
                    Label(peer.title, systemImage: incoming ? "arrow.down.left" : "arrow.up.right")
                  }
                  Text(
                    relation(edge.kind, incoming: incoming)
                      + (edge.context.map { " · " + $0 } ?? "")
                  )
                  .foregroundStyle(.secondary).lineLimit(2)
                }.frame(maxWidth: 240, alignment: .leading)
                #if TASKS
                  if edge.kind == "blocks", incoming {
                    Button("Remove prerequisite", systemImage: "xmark.circle") {
                      _ = change(n, "release", peer.id)
                    }.labelStyle(.iconOnly)
                  }
                #endif
              }
            }
          }.font(.caption)
        }
      }
    }.buttonStyle(.borderless)
  }

  private func relation(_ kind: String, incoming: Bool) -> String {
    switch kind {
    case "blocks": incoming ? "Prerequisite" : "Blocks"
    case "parentOf": incoming ? "Parent" : "Child"
    case "derivedFrom": incoming ? "Derived item" : "Derived from"
    case "duplicateOf": incoming ? "Duplicate" : "Original"
    case "references": incoming ? "Referenced by" : "References"
    default: "Related"
    }
  }

  @ViewBuilder private func actions(_ node: GraphSnapshot.Node) -> some View {
    if node.revision != nil && node.id != options.focus {
      Button("Focus") { options.focus = node.id }
    }
    #if TASKS
      if node.domain == .tasks && node.revision != nil && node.ref != nil
        && node.state != "canceled"
      {
        if layered {
          Button("Add prerequisite", systemImage: "link.badge.plus") {
            requiring = node.key
            navigator = true
          }
        }
        Button(node.state == "completed" ? "Reopen" : "Complete") { _ = change(node, "toggle") }
      }
      if node.state == "project" {
        Button("Open") {
          dismiss()
          w.browse(group: node.id)
        }
      }
    #endif
    if let ref = node.ref, node.state != "unavailable" {
      Button("Open") {
        dismiss()
        if ref.domain == w.kind, let url = URL(string: ref.address) {
          w.receive(url)
          #if JOURNAL
            w.reviewTarget = ref.id
          #endif
        } else {
          #if os(macOS)
            w.follow(ref)
          #else
            if let url = URL(string: ref.address) { openURL(url) }
          #endif
        }
      }
    }
  }

  @ViewBuilder private func conflictMenu(_ g: GraphSnapshot) -> some View {
    #if TASKS
      Menu {
        ForEach(g.conflicts.indices, id: \.self) { i in
          let e = g.conflicts[i]
          if let dependent = g.nodes.first(where: { $0.key == e.target }) {
            let name = g.nodes.first(where: { $0.key == e.source })?.title ?? "prerequisite"
            Button("Remove \(name) → \(dependent.title)") {
              _ = change(dependent, "release", String(e.source.dropFirst("Tasks/".count)))
            }
          }
        }
      } label: {
        Label(
          "\(g.conflicts.count) ignored to prevent a dependency cycle",
          systemImage: "exclamationmark.triangle"
        )
        .foregroundStyle(.orange)
      }
    #endif
  }

  #if TASKS
    private func change(_ node: GraphSnapshot.Node, _ command: String, _ value: String? = nil)
      -> Bool
    {
      guard let task = w.item(node.ref?.id), task.revision == node.revision else {
        message = "This task changed. Refresh before editing."
        return false
      }
      let success = w.change([task], command, value.map(TaskValue.project))
      message = success ? nil : w.error
      return success
    }
  #endif
}
