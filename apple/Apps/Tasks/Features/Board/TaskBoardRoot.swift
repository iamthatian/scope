#if TASKS && os(macOS)
import AppKit
import Combine

struct BoardStyle: Equatable {
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.displayScale == rhs.displayScale && lhs.dark == rhs.dark && lhs.rtl == rhs.rtl
      && lhs.bold == rhs.bold && lhs.accessibilityReduceMotion == rhs.accessibilityReduceMotion
      && lhs.locale == rhs.locale && lhs.isEnabled == rhs.isEnabled && lhs.paper == rhs.paper
      && lhs.cardSurface == rhs.cardSurface && lhs.inspectorInset == rhs.inspectorInset
  }
  var displayScale: CGFloat = 2
  var dark = false
  var rtl = false
  var bold = false
  var accessibilityReduceMotion = false
  var locale = Locale.current
  var isEnabled = true
  var inspectorInset: CGFloat = 0
  var paper = NSColor.textBackgroundColor
  var cardSurface = HaruColors.surfaceCard
}

@MainActor final class BoardRoot: NSView, BoardOperations {
  let w: TaskList
  private var open: (Todo) -> Void
  private let strip = BoardStrip.Strip()
  private var style = BoardStyle()
  private var composer: String?
  private var expanded = true
  private var selected: String?
  private var empty: BoardEmpty?
  private let error = NSTextField(labelWithString: "")
  /// Only failures that prevent the board itself from rendering its projection.
  private var boardError: String?
  private var active = false
  var projection = BoardProjection()
  private var loaded: Input?
  private var rendered: Presentation?
  private var dragSubscriptions = Set<AnyCancellable>()

  private struct Presentation: Equatable {
    let lanes: String
    let properties: Set<TaskPropertyKey>
    let hidden: Set<String>
    let capture, searching, filtering: Bool
    let style: BoardStyle

    @MainActor init(_ w: TaskList, _ style: BoardStyle) {
      self.style = style
      lanes = w.boardLanes
      properties = w.boardProperties
      hidden = w.hiddenBoardColumnIDs
      capture = w.canCapture
      searching = w.searchLoading
      filtering = w.hasActiveFilter
    }
  }
  private var lastSize = CGSize.zero

  private struct Input: Equatable {
    let revision: UInt64
    let catalog: UUID
    let grouping: String
    let hidden: Bool
    let filter: SearchFilter
    let day: Date
    let key: String
    @MainActor init(_ w: TaskList) {
      revision = w.rowsRevision
      catalog = w.catalogRevision
      grouping = w.boardGrouping
      hidden = w.boardHidden
      filter = w.filter
      day = Calendar.current.startOfDay(for: Date())
      key = w.viewPlaceKey
    }
  }

  override var isFlipped: Bool { true }
  init(w: TaskList, open: @escaping (Todo) -> Void) {
    self.w = w
    self.open = open
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(strip)
    error.textColor = HaruColors.validationError
    error.font = .systemFont(ofSize: 12)
    error.isHidden = true
    addSubview(error)
    let drag = DragSessionCoordinator.shared
    drag.$stateRevision.sink { [weak self] _ in
      MainActor.assumeIsolated { self?.refresh() }
    }.store(in: &dragSubscriptions)
  }
  required init?(coder: NSCoder) { fatalError("Programmatic Board") }

  func update(open: @escaping (Todo) -> Void, active: Bool, style: BoardStyle) {
    self.open = open
    let returning = !self.active
    self.active = active
    guard active else {
      if !returning { strip.endEditingSession() }
      return
    }
    self.style = style
    let input = Input(w)
    if loaded?.grouping != input.grouping || loaded?.key != input.key {
      composer = nil
      selected = w.boardColumns[w.viewPlaceKey]
      strip.resetPosition()
    }
    if loaded != input || projection.expires <= Date()
      || (returning && (w.attentionDrilldown != nil || w.filter.grouping == "Status")) {
      load()
    } else if lastSize != bounds.size || rendered != Presentation(w, style) {
      refresh()
    }
  }

  func load() {
    do {
      projection = try w.boardProjection()
      loaded = Input(w)
      boardError = nil
    } catch {
      boardError = error.localizedDescription
    }
    refresh()
  }

  override func layout() {
    super.layout()
    if lastSize != bounds.size { refresh() }
  }
  override var wantsUpdateLayer: Bool { true }
  override func updateLayer() { layer?.backgroundColor = style.paper.cgColor }

  private func refresh() {
    guard active, bounds.width > 4, bounds.height > 4 else { return }
    rendered = Presentation(w, style)
    lastSize = bounds.size
    needsDisplay = true
    error.isHidden = boardError == nil
    error.stringValue = boardError ?? ""
    error.frame = CGRect(x: 2, y: 2, width: bounds.width - 4, height: 15)
    let top: CGFloat = error.isHidden ? 2 : 31
    let rect = CGRect(x: 2, y: top, width: bounds.width - 4, height: max(0, bounds.height - top - 2))
    if strip.frame != rect { strip.frame = rect }
    let all = columns
    let hiddenIDs = w.hiddenBoardColumnIDs
    let visible = all.filter { !hiddenIDs.contains($0.id) }
    let concealed = all.filter { hiddenIDs.contains($0.id) }
    let count = CGFloat(max(1, visible.count + (concealed.isEmpty ? 0 : 1)))
    let available = rect.width - style.inspectorInset
    let width = available < 500 ? max(230, available - 32) : max(260, min(300, (available + 12) / count - 12))
    if selected == nil && rect.width < 500 {
      selected = visible.first { projection.cards[$0.id] != nil }?.id
    }
    let model = BoardStrip(ids: visible.map(\.id), hasHidden: !concealed.isEmpty, width: width,
      trailing: style.inspectorInset, selection: selected,
      save: { [weak self] id in
        guard let self else { return }
        self.selected = id
        self.w.boardColumns[self.w.viewPlaceKey] = id
      }, heading: { [weak self] i in
        guard let self, i < visible.count else { return nil }
        return self.heading(visible[i])
      }, hidden: { [weak self] in
        guard let self else { return nil }
        return BoardHidden(columns: concealed, counts: self.projection.cards.mapValues(\.count),
          expanded: self.expanded, toggle: { [weak self] in self?.expanded.toggle(); self?.refresh() },
          show: { [weak self] id in self?.selected = id; self?.w.hiddenBoardColumnIDs.remove(id) })
      })
    strip.update(model, environment: style)
    if projection.isEmpty && w.hasActiveFilter && !w.searchLoading {
      if empty == nil {
        let message = BoardEmpty()
        message.clear = { [weak self] in self?.w.clearFilterCriteria() }
        addSubview(message)
        empty = message
      }
      empty?.frame = CGRect(x: bounds.midX - 140, y: bounds.midY - 59, width: 280, height: 118)
    } else { empty?.removeFromSuperview(); empty = nil }
  }

  private var dragScope: DropPresentationID? {
    guard let window else { return nil }
    return DropPresentationID(windowID: window.windowNumber,
      paneID: ObjectIdentifier(w), surface: "board")
  }

  private func heading(_ c: Column) -> BoardHeading {
    let list = projection.cards[c.id] ?? []
    let drag = DragSessionCoordinator.shared
    let destination = dragScope.flatMap { drag.boardDestination(for: c.id, in: $0) }
    let canAdd = w.canCapture && !["done", "canceled"].contains(c.stage?.category ?? "")
      && (c.stage == nil || (w.currentProject.map { w.catalog.effectiveStages(for: $0.id) } ?? Stage.standard).contains { $0.id == c.id })
    var ordered = list
    var labels = [UUID: String]()
    var groups = [UUID: [BoardSlot]]()
    let lane = lanes
    if lane != "None" {
      let buckets = Dictionary(grouping: list) { slot -> String in
        switch lane {
        case "Priority": return ["No priority", "Low", "Medium", "High"][slot.task.priority ?? 0]
        case "Project": return slot.task.collectionID.map { w.catalog.label($0) } ?? "Inbox"
        default: return ""
        }
      }
      ordered = []
      for name in buckets.keys.sorted() {
        guard let group = buckets[name], let first = group.first else { continue }
        if !name.isEmpty { labels[first.id] = name }
        for item in group { groups[item.id] = group }
        ordered.append(contentsOf: group)
      }
    }

    let rows = BoardRows(w: w, columnID: c.id, rows: ordered, stage: c.stage, properties: w.boardProperties,
      destination: destination, labels: labels,
      open: { [weak self] in self?.open($0) },
      actions: { [weak self] row in
        guard let self else { return [] }
        let cards = groups[row.id] ?? list
        let index = self.w.filter.sort == nil ? cards.firstIndex { $0.id == row.id } : nil
        return BoardCommands(w: self.w, row: row).menu(
          up: index.flatMap { i in i > 0 ? { [weak self] in _ = self?.move(row, within: cards, column: c.id, to: i - 1) } : nil },
          down: index.flatMap { i in i + 1 < cards.count ? { [weak self] in _ = self?.move(row, within: cards, column: c.id, to: i + 1) } : nil })
      },
      hover: { [weak self] in self?.updateHover($0, columnID: c.id) },
      canDrop: { [weak self] values, _ in
        self?.w.boardCanDrop(values, column: c) ?? false
      },
      drop: { [weak self] values, next in
        self?.finishBoardDrop(values, next, column: c) ?? false
      })

    // The spatial placeholder communicates the destination; a column border
    // would be a competing second indicator.
    return BoardHeading(title: c.title, rows: rows,
      hide: { [weak self] in
        guard let self else { return }
        self.composer = nil
        self.expanded = true
        self.w.hiddenBoardColumnIDs.insert(c.id)
      }, add: canAdd ? { [weak self] in
        guard let self else { return }
        self.w.endSelection()
        self.composer = self.composer == c.id ? nil : c.id
        self.refresh()
      } : nil, context: composer == c.id && canAdd ? columnContext(c) : nil,
      dismiss: { [weak self] in self?.composer = nil; self?.refresh() },
      hover: { [weak self] in self?.updateHover($0, columnID: c.id) },
      drop: { [weak self] values, next in
        self?.finishBoardDrop(values, next, column: c) ?? false
      })
  }

  private func updateHover(_ next: TaskDropDestination?, columnID: String) {
    guard let scope = dragScope else { return }
    let drag = DragSessionCoordinator.shared
    if let next {
      drag.updateProposal(.taskDestination(next), from: scope)
    } else {
      drag.clearProposalIfMatching(from: scope) { proposal in
        if case .taskDestination(let current) = proposal { return current.containerID == columnID }
        return false
      }
    }
  }

  private func finishBoardDrop(_ values: [String], _ destination: TaskDropDestination,
    column c: Column) -> Bool {
    let previousError = w.error
    let ok = commitBoardDrop(values, to: destination, column: c)
    if !ok, let failure = w.error, !failure.isEmpty, failure != previousError {
      let taskCount = w.droppedTasks(from: values).count
      if taskCount > 0 {
        // Board drops fail as an operation, not as a board-rendering error. Replace the
        // generic library error route with a move-scoped presentation.
        w.feedback.clearOperation(id: "library.error")
        w.feedback.post(
          .taskMoveFailed(
            operationID: "task.move",
            count: taskCount,
            detail: failure
          ))
      }
    }
    refresh()
    // Local AppKit drops remain visually settled until AppKit's conclude
    // callback; external drops clear immediately.
    if DragSessionCoordinator.shared.localPayload == nil {
      DragSessionCoordinator.shared.endDrag(committed: ok)
    }
    return ok
  }
}
#endif
