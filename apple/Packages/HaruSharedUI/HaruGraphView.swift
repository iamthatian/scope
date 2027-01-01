import SwiftUI

typealias GraphState<Value> = SwiftUI.State<Value>

#if !TASKS
  struct GraphSheet: View {
    @ObservedObject var w: AppModel
    let focus: UUID
    let projection: GraphProjection
    @Environment(\.dismiss) private var dismiss
    var body: some View {
      NavigationStack {
        HaruGraphView(w: w, projection: projection, focus: focus)
          .padding().navigationTitle("Connections")
          .toolbar { HaruButton("Done") { dismiss() } }
      }
      #if os(macOS)
        .frame(minWidth: 640, idealWidth: 940, minHeight: 440, idealHeight: 620)
      #endif
    }
  }
#endif

private struct GraphOptions: Equatable, Codable {
  var projection: GraphProjection
  var focus: String?
  var depth = 2
  var dependencies = true
  var references = true
  var hierarchy = false
  var otherApps = true
  var completed = true
  var isolated = false
  var generation = 0
  var relations: [String] {
    if projection == .dependencies { return ["blocks"] }
    var values = references ? ["references", "related", "derivedFrom", "duplicateOf"] : []
    if dependencies { values.append("blocks") }
    if hierarchy { values.append("parentOf") }
    return values
  }
}

private struct GraphMenu: Identifiable {
  let id = UUID()
  let key: String
  let point: CGPoint
  var dropped = [UUID]()
  var connecting = false
  var target: String?
  var input = false
}

struct HaruGraphView: View {
  #if TASKS
    @Environment(\.taskInspectorInset) private var inspectorInset
  #endif
  @ObservedObject var w: AppModel
  @ObservedObject private var privacy = Privacy.shared
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  @Environment(\.horizontalSizeClass) private var sizeClass
  @GraphState private var options: GraphOptions
  // Only GraphCanvas observes pointer updates.
  @GraphState private var scene = GraphInteraction()
  @GraphState private var graph: GraphSnapshot?
  @GraphState private var message: String?
  @GraphState private var menu: GraphMenu?
  @GraphState private var searching = false
  @GraphState private var query = ""
  @GraphState private var index = 0
  @GraphState private var minimap = false
  @GraphState private var settings = false
  @GraphState private var arrange = false
  @GraphState private var resetKeys = Set<String>()
  @GraphState private var ready = false
  let embeddedOpen: ((Row) -> Void)?
  private let base: String

  init(
    w: AppModel, projection: GraphProjection, focus: UUID? = nil,
    embeddedOpen: ((Row) -> Void)? = nil
  ) {
    self.w = w
    self.embeddedOpen = embeddedOpen
    let key = "Graph.v2." + w.kind.rawValue + "." + (focus?.uuidString ?? w.viewKey)
    base = key
    let saved = w.graphPositions[key].flatMap {
      try? JSONDecoder().decode(GraphOptions.self, from: $0)
    }
    _options = GraphState(
      initialValue: saved
        ?? GraphOptions(
          projection: projection == .dependencies ? .dependencies : .all,
          focus: focus?.uuidString, dependencies: projection != .backlinks, hierarchy: focus != nil && w.kind == .tasks))
  }
  private var focusKey: String? { options.focus.map { w.kind.rawValue + "/" + $0 } }
  private var layered: Bool { options.projection == .dependencies }
  private var scope: String {
    base + "." + options.projection.rawValue + "." + (options.focus ?? "")
  }
  private struct Search: Equatable {
    let query: String
    let layout: UUID
  }
  @GraphState private var result: Search?
  @GraphState private var found = [String]()
  private var search: Search { Search(query: query, layout: scene.layout.identity) }
  private var matches: [String] { result == search ? found : [] }

  var body: some View {
    VStack(spacing: 0) {
      if !privacy.locked {
        controls.padding(.horizontal, 12).padding(.vertical, 6)
          #if TASKS
          .anchorPreference(key: TaskControlsBottom.self, value: .bottom) { $0 }
          #endif
        if let message {
          Text(message).font(.caption).foregroundStyle(.secondary).padding(6)
        }
        GeometryReader { proxy in
          ZStack {
            if graph != nil && !scene.layout.keys.isEmpty {
              GraphCanvas(
                scene: scene, tint: w.kind.tint, minimap: minimap, action: handle,
                selectionChanged: updateSelection)
                #if TASKS && os(macOS)
                .haruStringDrop { values, point in
                  guard let key = scene.hit(point), let target = task(key) else { return false }
                  let rows = w.droppedTasks(from: values)
                  guard !rows.isEmpty, !rows.contains(where: { $0.id == target.id }) else { return false }
                  menu = GraphMenu(key: key, point: point, dropped: rows.map(\.id), connecting: true)
                  return true
                }
                #endif
            } else if graph != nil {
              VStack(spacing: 10) {
                Text("No visible connections").foregroundStyle(.secondary)
                NativePanel("Show unconnected") { options.isolated = true }.frame(width: 180).disabled(options.isolated)
              }
            } else if message == nil {
              ProgressView()
            }
            Color.clear.frame(width: 1, height: 1)
              .haruAnchoredPopover(native: true,
                id: "graph-menu",
                isPresented: Binding(
                  get: { menu != nil },
                  set: { if !$0 { menu = nil } }
                )
              ) {
                if let item = menu { actions(item) }
              }
              .position(menu?.point ?? .zero)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .clipped()
          .onChange(of: proxy.size, initial: true) {
            scene.size = proxy.size
            ready = proxy.size.width > 1 && proxy.size.height > 1
          }
          .overlay(alignment: .topTrailing) {
            if searching {
              find.padding(10)
                #if TASKS
                .padding(.trailing, inspectorInset)
                #endif
            }
          }
        }
      }
    }
    .task(id: ready && !privacy.locked ? options : nil) {
      if ready && !privacy.locked { await load() }
    }
    .onChange(of: w.items) { options.generation += 1 }
    .onChange(of: w.catalog.records) { options.generation += 1 }
    #if TASKS
      .onChange(of: w.visible.map(\.id)) { options.generation += 1 }
    #endif
    .onChange(of: privacy.locked) {
      if privacy.locked {
        teardown()
        if embeddedOpen == nil { dismiss() }
      }
    }
    .onDisappear { teardown() }
  }

  private var controls: some View {
    HStack(spacing: 10) {
      #if TASKS
        #if !os(macOS)
          if options.focus != nil {
            NativeChoice(label: "Back to task", title: "", symbol: "chevron.left",
              action: { w.returnToGraphTask() }).haruTooltip("Back to task")
          }
        #endif
        let dependencies = options.projection == .dependencies
        if sizeClass == .compact {
          let name = dependencies ? "Dependencies" : "Connections"
          NativeChoice(label: name, title: name, items: [
            .init(title: "Dependencies", symbol: "arrow.triangle.branch", checked: dependencies) {
              options.projection = .dependencies
            },
            .init(title: "Connections", symbol: "point.3.connected.trianglepath.dotted", checked: !dependencies) {
              options.projection = .all
            }
          ])
        } else {
          NativePanel([.segments("Connections", ["Dependencies", "Connections"], dependencies ? 0 : 1) {
            options.projection = $0 == 0 ? .dependencies : .all
          }]).frame(maxWidth: 260)
        }
      #else
        Text("Connections").font(.headline)
      #endif
      Spacer(minLength: 0)
      if sizeClass != .compact {
        NativeChoice(label: "Zoom out", title: "", symbol: "minus", action: {
          scene.camera.zoom(scene.camera.scale / 1.25, at: scene.midpoint)
          scene.redraw()
        }).haruTooltip("Zoom out")
        NativeChoice(label: "Zoom in", title: "", symbol: "plus", action: {
          scene.camera.zoom(scene.camera.scale * 1.25, at: scene.midpoint)
          scene.redraw()
        }).haruTooltip("Zoom in")
      }
      NativeChoice(label: "Fit graph", title: "", symbol: "arrow.up.left.and.arrow.down.right",
        action: { scene.fit() })
      .haruTooltip("Fit graph")
      Button {
        searching = true
      } label: {
        Image(systemName: "magnifyingglass")
      }
      .keyboardShortcut("f", modifiers: .command).haruTooltip(command: .find, title: String(localized: "Find in graph"))
      NativeChoice(label: "Graph options", title: "", symbol: "slider.horizontal.3", action: { settings.toggle() })
      .haruTooltip("Graph options")
      .haruAnchoredPopover(native: true,id: "graph-preferences", isPresented: $settings) { preferences }
    }.buttonStyle(.plain)
  }

  private var preferences: some View {
    var rows = [NativePanel.Row]()
    if options.focus != nil {
      rows.append(.segments("Depth", ["1 hop", "2 hops", "3 hops"], options.depth - 1) { options.depth = $0 + 1 })
    }
    rows.append(.flag("Completed tasks", $options.completed))
    if !layered {
      #if TASKS
      rows.append(.flag("Dependencies", $options.dependencies))
      rows.append(.flag("Task hierarchy", $options.hierarchy))
      rows.append(.flag("References and related items", $options.references))
      #endif
      rows.append(.flag("Other Haru apps", $options.otherApps))
    }
    rows.append(.flag("Show unconnected", $options.isolated))
    rows.append(.flag("Minimap", $minimap))
    rows.append(.action("Arrange graph") {
      arrange = true
      options.generation += 1
      settings = false
    })
    rows.append(.action("Reset layout") {
      scene.pins = [:]
      savePins()
      arrange = true
      options.generation += 1
      settings = false
    })
    if let graph {
      if let minutes = graph.criticalMinutes {
        rows.append(.action("Critical path · \(minutes) min") {
          scene.critical = scene.critical.isEmpty ? Set(graph.criticalPath) : []
          scene.redraw()
        })
      }
      #if TASKS
      for edge in graph.conflicts {
        let target = scene.layout.nodes[edge.target]?.title ?? edge.target
        rows.append(.action("Remove ignored cycle · " + target) { remove(edge) })
      }
      #endif
    }
    return ViewThatFits(in: .vertical) {
      preferenceContent(rows)
      ScrollView { preferenceContent(rows) }.frame(maxHeight: 420)
    }.frame(width: 258)
  }

  private func preferenceContent(_ rows: [NativePanel.Row]) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      NativePanel(rows)
      if graph != nil {
        let tasks = scene.layout.nodes.values.filter { $0.domain == .tasks }.count
        Text("\(tasks) tasks · \(scene.layout.keys.count-tasks) other items · \(scene.layout.edges.count) links")
          .foregroundStyle(.secondary).font(.caption)
      }
    }.padding(14).fixedSize(horizontal: false, vertical: true)
  }

  private var find: some View {
    HStack {
      PopoverField(text: $query, placeholder: String(localized: "Find in graph"), search: true,
        escape: closeFind, submit: next)
      Text("\(matches.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      HaruButton("Next match", systemImage: "chevron.down", action: next).labelStyle(.iconOnly).disabled(matches.isEmpty)
        .haruTooltip(String(localized: "Next match"))
      Button("Close", systemImage: "xmark", action: closeFind).labelStyle(.iconOnly)
        .keyboardShortcut(.cancelAction).haruTooltip(String(localized: "Close"), shortcut: .escape)
    }.buttonStyle(.plain).padding(6).frame(width: 280).background(
      .regularMaterial, in: .rect(cornerRadius: 9)
    )
    .task(id: search) {
      let request = search
      let layout = scene.layout
      guard let keys = try? await Self.graphResult({ layout.matchingKeys(request.query) }),
        request == search, searching, !privacy.locked, !Task.isCancelled else { return }
      index = 0
      found = keys
      result = request
      scene.matches = Set(keys)
      scene.redraw()
    }
  }
  private func next() {
    let keys = matches
    guard !keys.isEmpty else { return }
    scene.locate(keys[index % keys.count])
    index += 1
  }
  private func closeFind() {
    searching = false
    query = ""
    found = []
    result = nil
    scene.matches = []
    scene.redraw()
  }

  private func updateSelection(_ keys: Set<String>) {
    #if TASKS
      let ids = Set(
        keys.compactMap { scene.layout.nodes[$0]?.ref }.filter { $0.domain == .tasks }.map(\.id))
      if ids != w.graphSelection { w.graphSelection = ids }
    #endif
  }
  private func remember() {
    guard !scene.scope.isEmpty else { return }
    let state = GraphMemory(
      camera: scene.camera, selection: scene.selection, positions: scene.layout.boxes)
    w.graphPositions[scene.scope] = try? JSONEncoder().encode(state)
  }
  private func savePins() {
    GraphTrace.measure("Persistence") {
      guard !scene.scope.isEmpty else { return }
      UserDefaults.standard.set(try? JSONEncoder().encode(scene.pins), forKey: scene.scope)
    }
  }
  private func teardown() {
    GraphTrace.measure("Teardown") {
      if scene.dragging { scene.cancel() }
      remember()
      w.graphPositions[base] = try? JSONEncoder().encode(options)
      scene.revision += 1
      scene.scope = ""
      scene.geometry = GraphGeometry(GraphLayout())
      graph = nil
      settings = false
      closeFind()
      menu = nil
    }
  }

  // A native projection or layout already in progress may outlive its window.
  // Let cancellation release the view immediately. Only value inputs travel
  // with the worker, and cancelled results never reach the scene.
  private static func graphResult<Value: Sendable>(
    _ work: @escaping @Sendable () async throws -> Value
  ) async throws -> Value {
    let results = AsyncThrowingStream<Value, Error> { continuation in
      let worker = Task.detached(priority: .userInitiated) {
        do {
          try Task.checkCancellation()
          let result = try await work()
          continuation.yield(result)
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in worker.cancel() }
    }
    for try await result in results {
      try Task.checkCancellation()
      return result
    }
    throw CancellationError()
  }

  private func load() async {
    do {
      var ids: [String]?
      #if TASKS
        if options.focus == nil { ids = w.visible.map { $0.id.uuidString } }
      #endif
      let request = try Storage.Request(
        w.kind,
        .graph(
          projection: options.projection.rawValue,
          focus: options.focus, depth: UInt8(options.focus == nil ? 1 : options.depth),
          direction: "both",
          flow: "spatial", hideCompleted: false, projectId: nil, ids: ids,
          relations: options.relations,
          domains: options.otherApps ? nil : [w.kind.rawValue]))
      let raw = try await Self.graphResult { try await GraphReader.shared.read(request) }
      #if TASKS
        let snapshot = options.projection == .all && options.relations.contains("related")
          ? raw.includingHabits(w.catalog) : raw
      #else
        let snapshot = raw
      #endif
      try Task.checkCancellation()
      let key = scope
      let focus = focusKey
      let config = options
      let switching = scene.scope != key
      let memory = w.graphPositions[key].flatMap {
        try? JSONDecoder().decode(GraphMemory.self, from: $0)
      }
      let saved =
        UserDefaults.standard.data(forKey: key).flatMap {
          try? JSONDecoder().decode([String: CGPoint].self, from: $0)
        } ?? [:]
      while !Task.isCancelled {
        while scene.dragging { try await Task.sleep(for: .milliseconds(35)) }
        let revision = scene.revision
        let prior = switching ? memory?.positions ?? [:] : scene.layout.boxes
        let previous = arrange ? [:] : prior.filter { !resetKeys.contains($0.key) }
        let pins = switching ? saved : scene.pins
        let aspect = scene.size.width / max(1, scene.size.height)
        let geometry = try await Self.graphResult {
          let layout = GraphTrace.measure("Layout") {
            GraphLayout(
              snapshot, focus: focus, aspect: aspect, isolated: config.isolated,
              hideCompleted: !config.completed, previous: previous, pins: pins)
          }
          return GraphGeometry(layout)
        }
        guard !Task.isCancelled, !privacy.locked, config == options else { return }
        if revision != scene.revision || scene.dragging { continue }
        if switching { remember() }
        let wasEmpty = scene.layout.keys.isEmpty
        scene.scope = key
        scene.revision += 1
        scene.geometry = geometry
        scene.pins = pins
        scene.edge = nil
        scene.hover = nil
        scene.critical = []
        if switching { scene.selection = memory?.selection ?? Set([focus].compactMap { $0 }) }
        scene.selection.formIntersection(geometry.layout.keys)
        scene.matches = []
        updateSelection(scene.selection)
        if switching, let camera = memory?.camera {
          scene.camera = camera
        } else if switching || arrange || wasEmpty {
          scene.fit()
        }
        arrange = false
        resetKeys = []
        graph = snapshot
        message =
          snapshot.truncated
          ? "Showing a limited graph. Focus on an item to explore more."
          : geometry.layout.hiddenPrerequisites.isEmpty
            ? nil : "✓ marks a hidden completed prerequisite"
        scene.redraw()
        break
      }
    } catch {
      guard !Task.isCancelled else { return }
      graph = nil
      message = error.localizedDescription
    }
  }

  private func handle(_ action: GraphAction) {
    switch action {
    case .save: savePins()
    case .open(let key): open(key)
    case .menu(let key, let point):
      if !scene.selection.contains(key) {
        scene.selection = [key]
        scene.redraw()
      }
      menu = GraphMenu(key: key, point: point)
    case .connect(let key, let target, let input, let point):
      #if TASKS
        if layered, let target {
          connect(key, target, input ? .require : .blocks)
        } else {
          menu = GraphMenu(key: key, point: point, connecting: true, target: target, input: input)
        }
      #endif
    case .remove(let i):
      #if TASKS
        if scene.layout.edges.indices.contains(i) { remove(scene.layout.edges[i]) }
      #endif
    }
  }

  private func open(_ key: String) {
    #if TASKS
    if let node = scene.layout.nodes[key], node.state == "habit", let habit = w.catalog.activeGroup(node.id) {
      if embeddedOpen == nil { dismiss() }
      w.openHabit(habit)
      return
    }
    #endif
    guard let n = scene.layout.nodes[key], let ref = n.ref, n.state != "unavailable" else { return }
    if ref.domain == w.kind, let embeddedOpen, let row = w.item(ref.id) {
      embeddedOpen(row)
      return
    }
    if ref.domain == w.kind, let url = URL(string: ref.address) {
      dismiss()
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

  private func actions(_ item: GraphMenu) -> some View {
    let key = item.key
    var rows = [NativePanel.Row]()
    func add(_ title: String, _ perform: @escaping () -> Void) {
      rows.append(.action(title, perform))
    }
    if !item.connecting, let node = scene.layout.nodes[key] {
      add("Open") {
        menu = nil
        open(key)
      }
      if node.domain == w.kind && node.revision != nil && key != focusKey {
        add("Focus here") {
          menu = nil
          #if TASKS
            w.showGraph(UUID(uuidString: node.id))
          #else
            options.focus = node.id
          #endif
        }
      }
      if scene.pins[key] != nil {
        add("Unpin") {
          menu = nil
          scene.pins[key] = nil
          savePins()
        }
      }
      add(scene.selection.count > 1 ? "Arrange selection" : "Reset position") {
        menu = nil
        resetKeys = scene.selection
        for k in resetKeys { scene.pins[k] = nil }
        savePins()
        options.generation += 1
      }
    }
    #if TASKS
      if let row = task(key) {
        if !item.dropped.isEmpty {
          func relate(_ tool: TaskTool) {
            menu = nil
            let sources = item.dropped.compactMap { w.item($0) }
            guard sources.count == item.dropped.count, let target = task(key) else {
              message = "Choose available tasks."
              return
            }
            if !w.connectTasks(sources, to: target, tool: tool) { message = w.error }
          }
          if item.dropped.count == 1 { add("Blocks") { relate(.blocks) } }
          add("Blocked by") { relate(.require) }
          add("Related to") { relate(.related) }
          add("Set as parent") { relate(.parent) }
        } else if !item.connecting {
          #if os(macOS)
          if w.canOpenBeside {
            add("Open beside") { menu = nil; w.openBeside(.task(row.id)) }
          }
          #endif
          add("Add connection…") {
            menu = nil
            w.present(layered ? .require : .related, [row])
          }
          add(row.completed == nil ? "Complete" : "Reopen") {
            menu = nil
            w.toggle(row)
          }
        } else if let target = item.target {
          add("Blocks") { connect(key, target, .blocks) }
          add("Blocked by") { connect(key, target, .require) }
          add("Related to") { connect(key, target, .related) }
          add("Set as parent") { connect(key, target, .parent) }
        } else {
          add("Connect to an existing task…") {
            menu = nil
            w.present(layered ? (item.input ? .require : .blocks) : .related, [row])
          }
          add("Create a connected task…") {
            menu = nil
            w.present(
              layered ? (item.input ? .createBlocking : .createBlocked) : .createRelated, [row])
          }
        }
      }
    #endif
    return NativePanel(rows).padding(14).frame(width: 258)
  }

  #if TASKS
    private func task(_ key: String) -> Todo? {
      guard let node = scene.layout.nodes[key], node.domain == .tasks,
        let row = w.item(UUID(uuidString: node.id)),
        !row.trashed, row.revision == node.revision
      else { return nil }
      return row
    }
    private func connect(_ key: String, _ target: String, _ tool: TaskTool) {
      menu = nil
      guard let a = task(key), let b = task(target), a.id != b.id else {
        message = "Choose two available tasks."
        return
      }
      if !w.connectTasks([a], to: b, tool: tool) { message = w.error }
    }
    private func remove(_ e: GraphSnapshot.Edge) {
      let conflict = graph?.conflicts.contains(e) == true
      guard e.target.hasPrefix("Tasks/"),
        let b = task(e.target)
          ?? (conflict ? w.item(UUID(uuidString: String(e.target.dropFirst(6)))) : nil),
        !b.trashed
      else {
        message = "Edit the original reference in its source."
        return
      }
      if e.dependency {
        w.change([b], "release", .project(String(e.source.dropFirst("Tasks/".count))))
      } else if let a = task(e.source) {
        if e.hierarchy && b.parentID == a.id.uuidString {
          w.change([b], "parent")
        } else if e.kind == "related",
          let link = a.links.first(where: { $0.target == b.ref && $0.relation == .related })
        {
          w.organize([a], "unlink", name: link.id.uuidString)
        } else {
          message = "Edit the original reference in its source."
        }
      }
    }
  #endif
}
