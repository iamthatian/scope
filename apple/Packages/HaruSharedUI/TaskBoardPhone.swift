#if TASKS && os(iOS)
  import SwiftUI

  // A lazy stack can query each element twice, once for structure and once
  // for layout. Keep that probe independent of the full card builder.
  private struct BoardItem<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
  }

  // The last child is the scroll viewport. The horizontal stack supplies
  // both dimensions, so scrolling content never determines column size.
  private struct BoardColumnLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
      proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
      let width = max(0, bounds.width - 20)
      var y = bounds.minY + 10
      let header = ProposedViewSize(width: width, height: nil)
      for view in subviews.dropLast() {
        let height = view.sizeThatFits(header).height
        view.place(at: CGPoint(x: bounds.minX + 10, y: y), proposal: header)
        y += height + 12
      }
      subviews.last?.place(at: CGPoint(x: bounds.minX + 10, y: y),
        proposal: ProposedViewSize(width: width, height: max(0, bounds.maxY - 10 - y)))
    }
  }

  struct TaskBoard: View, BoardOperations {
    @Environment(\.taskInspectorInset) private var inspectorInset
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var w: TaskList
    let open: (Todo) -> Void
    @PlanningState private var quickAddColumn: String?
    @PlanningState private var expandedHiddenColumns = true
    @PlanningState private var firstColumn: String?
    let embedded: Bool
    @StateObject private var data: BoardData

    // StateObject evaluates the factory once when SwiftUI mounts this board.
    // Build the first layout with real columns and cards, including the saved
    // scroll target, instead of laying out an empty board and replacing it.
    @MainActor private final class BoardData: ObservableObject {
      @Published var projection = BoardProjection()
      var loaded: Input?

      init(_ w: TaskList) {
        if let initial = try? w.boardProjection() {
          projection = initial
          loaded = Input(w)
        }
        // A failed first query is retried by Refresh, which can publish errors.
      }
    }

    init(w: TaskList, open: @escaping (Todo) -> Void, embedded: Bool = false) {
      self.w = w
      self.open = open
      self.embedded = embedded
      _data = StateObject(wrappedValue: BoardData(w))
    }

    var projection: BoardProjection {
      get { data.projection }
      nonmutating set { data.projection = newValue }
    }
    private var cards: [String: [BoardSlot]] { projection.cards }
    @PlanningState var targetedColumnID: String?
    @PlanningState var targetedCardID: UUID?
    @PlanningState private var showDisplayPopover = false
    private struct Input: Equatable {
      let revision: UInt64
      let grouping: String
      let hidden: Bool
      let filter: SearchFilter
      let day: Date

      @MainActor init(_ w: TaskList) {
        revision = w.rowsRevision
        grouping = w.boardGrouping
        hidden = w.boardHidden
        filter = w.filter
        day = Calendar.current.startOfDay(for: .now)
      }
    }

    // Observe layout changes in this small child so a switch doesn't evaluate
    // every visible column. Reconcile a dormant board only when it returns.
    private struct Refresh: View {
      @ObservedObject var w: TaskList
      let embedded: Bool
      let input: Input
      let changed: (Input?, Input?) -> Void

      var body: some View {
        Color.clear.onChange(of: !embedded || w.layout == .board ? input : nil,
                             initial: true, changed)
      }
    }

    func load() {
      do {
        projection = try w.boardProjection()
        data.loaded = Input(w)
      }
      catch { w.error = error.localizedDescription }
    }
    var body: some View {
      VStack(alignment: .leading, spacing: 14) {
          HStack {
            Button {
              showDisplayPopover.toggle()
            } label: {
              Label("Display · \(Kind.tasks.groupingDisplayName(grouping))", systemImage: "slider.horizontal.3")
                .font(HaruTypography.compactControlMedium)
                .foregroundStyle(showDisplayPopover ? Kind.tasks.tint : HaruColors.textSecondary)
                .haruToolPill(active: showDisplayPopover, tint: Kind.tasks.tint)
            }
            .buttonStyle(.plain)
            .haruTooltip(command: .display, description: Kind.tasks.groupingDisplayName(grouping))
            .fixedSize()
            .haruAnchoredPopover(id: "board-ios-display", isPresented: $showDisplayPopover) {
              TaskBoardDisplay(w: w)
            }
            Spacer()
          }
        if let e = w.error { Text(e).foregroundStyle(HaruColors.validationError).font(.callout) }
        GeometryReader { geo in
          let all = columns
          let hiddenIDs = w.hiddenBoardColumnIDs
          let visible = all.filter { !hiddenIDs.contains($0.id) }
          let concealed = all.filter { hiddenIDs.contains($0.id) }
          let count = CGFloat(max(1, visible.count + (concealed.isEmpty ? 0 : 1)))
          let available = geo.size.width - inspectorInset
          let width =
            available < 500
            ? max(230, available - 32) : max(260, min(300, (available + 12) / count - 12))
          PhoneBoardColumns(columns: visible, hasHidden: !concealed.isEmpty,
            width: width, first: $firstColumn) { target in
            if let target {
              return AnyView(column(target, list: cards[target.id] ?? []).frame(width: width))
            }
            return AnyView(hiddenColumns(concealed, cards: cards).frame(width: width))
          }
            .onChange(of: firstColumn) {
              if let firstColumn { w.boardColumns[w.viewKey] = firstColumn }
            }
            .onChange(of: projection.isEmpty, initial: true) {
              if let saved = w.boardColumns[w.viewKey], visible.contains(where: { $0.id == saved }) {
                firstColumn = saved
              } else if geo.size.width < 500 && !projection.isEmpty {
                firstColumn = visible.first { cards[$0.id] != nil }?.id
              }
            }
        }
        .overlay {
          if projection.isEmpty && w.hasActiveFilter && !w.searchLoading {
            TaskFilterEmptyState(w: w).padding().background(.regularMaterial, in: .rect(cornerRadius: 12))
          }
        }
      }.padding(2).background(Paper())
        .background {
          Refresh(w: w, embedded: embedded, input: Input(w)) { old, new in
            if old?.grouping != new?.grouping, quickAddColumn != nil { quickAddColumn = nil }
            guard let new, data.loaded != new || projection.expires <= Date()
              || (old == nil && (w.attentionDrilldown != nil || w.filter.grouping == "Status"))
            else { return }
            load()
          }
        }
    }
    private func hiddenColumns(_ concealed: [Column], cards: [String: [BoardSlot]]) -> some View {
      VStack(alignment: .leading, spacing: 12) {
        Button {
          withAnimation(HaruMotion.taskChange(reduceMotion: reduceMotion)) {
            expandedHiddenColumns.toggle()
          }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "chevron.right")
              .font(.caption)
              .rotationEffect(.degrees(expandedHiddenColumns ? 90 : 0))
            Text("Hidden columns").font(.headline)
            Text("\(concealed.count)").foregroundStyle(.secondary)
          }
          .frame(minHeight: 28)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .haruTooltip(String(localized: "Hidden columns"))
        if expandedHiddenColumns {
          ScrollView {
            LazyVStack(spacing: 9) {
              ForEach(concealed) { c in
                Button {
                  w.hiddenBoardColumnIDs.remove(c.id)
                  firstColumn = c.id
                } label: {
                  HStack {
                    if let stage = c.stage { Image(systemName: stage.symbol).foregroundStyle(stage.tint) }
                    Text(c.title).lineLimit(2)
                    Spacer()
                    Text("\(cards[c.id]?.count ?? 0)").monospacedDigit().foregroundStyle(.secondary)
                    Image(systemName: "eye").foregroundStyle(.secondary)
                  }
                  .padding(10)
                  .background(HaruColors.primaryTone(opacity: 0.045), in: .rect(cornerRadius: 8))
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .haruTooltip(String(localized: "Show column"), description: c.title)
                .accessibilityHint("Show column")
              }
            }
          }.scrollIndicators(.hidden)
        }
      }
      .padding(10)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    func column(_ c: Column, list: [BoardSlot]) -> some View {
      let incoming = incomingCard(c, existing: list)
      let highlight = targetedColumnID == c.id && incoming == nil
      let properties = w.boardProperties
      let lane = lanes
      let groups = lane == "None" ? [:] : Dictionary(grouping: list) { slot -> String in
        let r = slot.task
        switch lane {
        case "Priority": return ["No priority", "Low", "Medium", "High"][r.priority ?? 0]
        case "Project": return r.collectionID.map { w.catalog.label($0) } ?? "Inbox"
        default: return ""
        }
      }
      return BoardColumnLayout {
        HStack {
          if let s = c.stage { Image(systemName: s.symbol).foregroundStyle(s.tint) }
          Text(c.title).font(.headline).lineLimit(2)
          // Animating the initial 0 → count change rasterizes glyphs on
          // every scroll while the column is loading on macOS.
          Text("\(list.count)")
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
              .contentTransition(reduceMotion ? .identity : .numericText(value: Double(list.count)))
              .animation(HaruMotion.taskChange(reduceMotion: reduceMotion), value: list.count)
          Spacer()
          HaruActionPopover {
            HaruButton("Hide column", systemImage: "eye.slash") {
              if quickAddColumn == c.id { quickAddColumn = nil }
              w.hiddenBoardColumnIDs.insert(c.id)
              expandedHiddenColumns = true
            }
          } label: {
            Image(systemName: "ellipsis").frame(width: 24, height: 26).contentShape(Rectangle())
          }
          .accessibilityLabel("Column options")
          .haruTooltip(String(localized: "Column options"))
          if w.canCapture && !["done", "canceled"].contains(c.stage?.category ?? "")
            && (c.stage == nil
              || (w.currentProject?.planning?.stages ?? Stage.standard).contains(where: {
                $0.id == c.id
              }))
          {
            Button {
                w.openComposer(columnContext(c))
            } label: {
              Image(systemName: "plus").padding(6)
            }.buttonStyle(.plain)
            .haruTooltip("Add to " + c.title).accessibilityLabel("Add to " + c.title)
          }
        }
        .frame(minHeight: 28)
        if list.isEmpty && incoming == nil && targetedColumnID != c.id {
          Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 9) {
              if lane == "None" {
                let preview = previewCards(list)
                ForEach(list) { r in
                  BoardItem { card(r.task, within: list, column: c, preview: preview[r.id], properties: properties) }
                }
              } else {
                ForEach(groups.keys.sorted(), id: \.self) { group in
                  if !group.isEmpty { Text(group).font(.caption.bold()).foregroundStyle(.secondary) }
                  let cards = groups[group] ?? []
                  let preview = previewCards(cards)
                  ForEach(cards) { r in
                    BoardItem { card(r.task, within: cards, column: c, preview: preview[r.id], properties: properties) }
                  }
                }
              }
              if let incoming {
                cardBody(incoming, stage: c.stage, properties: properties, gap: false)
                  .allowsHitTesting(false).accessibilityHidden(true)
              } else if list.isEmpty && targetedColumnID == c.id {
                RoundedRectangle(cornerRadius: 10).strokeBorder(
                  HaruColors.secondaryTone(opacity: 0.2), style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                ).frame(height: 56).accessibilityLabel("Empty column")
              }
            }
          }.scrollIndicators(.hidden)
        }
      }
        .clipped()
        .background(
          highlight
            ? AnyShapeStyle(Kind.tasks.tint.opacity(0.08))
            : AnyShapeStyle(HaruColors.primaryTone(opacity: 0.025)),
          in: .rect(cornerRadius: 12)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 12)
            .stroke(
              highlight ? Kind.tasks.tint.opacity(0.6) : Color.clear,
              lineWidth: highlight ? 1.5 : 0.75)
        )
        .haruSpatialStringDrop { values, _ in
          let events = w.droppedCalendarEvents(from: values)
          if !events.isEmpty {
            let ok = w.createTasks(from: events)
            DragSessionCoordinator.shared.endDrag(committed: ok)
            return ok
          }
          let dropped = w.droppedTasks(from: values)
          let ok = dropTasks(dropped, into: c)
          DragSessionCoordinator.shared.endDrag(committed: ok)
          return ok
        } isTargeted: { targeted in
          withAnimation(DragSessionCoordinator.shared.activeTaskIDs.isEmpty
            ? HaruMotion.taskFeedback(reduceMotion: reduceMotion) : nil) {
            if targeted {
              targetedColumnID = c.id
            } else if targetedColumnID == c.id {
              targetedColumnID = nil
            }
          }
        }
    }
    private func cardBody(_ r: Todo, stage: Stage?, properties: Set<TaskPropertyKey>, gap: Bool) -> some View {
      let closed = r.completed != nil || r.canceled != nil
      let source = TaskInlineProperties(w: w, row: r, properties: properties, columnStage: stage)
      return surface(PhoneBoardCard(source: source) { open(r) },
        isClosed: closed, gap: gap)
    }

    private func surface<Content: View>(_ content: Content, isClosed: Bool, gap: Bool) -> some View {
      content
      // Shadow the card silhouette. Shadowing the whole stack rasterizes
      // every label and chip into the effect layer as cards scroll.
      .background {
        RoundedRectangle(cornerRadius: 10)
          .fill(Paper())
          .shadow(color: HaruColors.blackOverlay(opacity: 0.04), radius: 2, y: 1)
      }
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .stroke(HaruColors.primaryTone(opacity: 0.08), lineWidth: 0.75)
      )
      // An idle card needs no safe-area layout region.
      .padding(.top, gap ? 36 : 0)
      .overlay(alignment: .top) {
        if gap {
          DropInsertionGapView(
            indentLevel: 0,
            leadingBase: 0,
            height: 30
          )
          .padding(.bottom, 6)
        }
      }
      .animation(reduceMotion || !gap ? nil : DragDropTuning.displacementSpring, value: gap)
      .opacity(isClosed ? 0.62 : 1)
      .animation(HaruMotion.taskFeedback(reduceMotion: reduceMotion), value: isClosed)
    }

    private func actions(_ r: Todo, within cards: [BoardSlot], column c: Column) -> TaskContextMenu {
      let index = (w.filter.sort == nil && cards.count > 1)
        ? cards.firstIndex(where: { $0.id == r.id })
        : nil
      return TaskContextMenu(
        w: w,
        row: r,
        targets: [r],
        onOpen: { w.selected = r.id },
        onMoveUp: index.flatMap { i in i > 0 ? { _ = move(r, within: cards, column: c.id, to: i - 1) } : nil },
        onMoveDown: index.flatMap { i in
          i + 1 < cards.count ? { _ = move(r, within: cards, column: c.id, to: i + 1) } : nil
        }
      )
    }

    private func standardCard(_ r: Todo, slot: Todo, within cards: [BoardSlot], column c: Column,
      properties: Set<TaskPropertyKey>, gap: Bool) -> some View {
      cardBody(r, stage: c.stage, properties: properties, gap: gap)
      .haruDraggable(
        payload: { slot.referenceText },
        onBegin: { DragSessionCoordinator.shared.beginTaskDrag(ids: [slot.id]) },
        onEnd: { DragSessionCoordinator.shared.endDrag(committed: $0) }
      ) {
        TaskRowDragPreview(row: slot, width: 240)
      }
      .haruContextMenu { actions(r, within: cards, column: c) }
    }

    func card(_ slot: Todo, within cards: [BoardSlot], column c: Column, preview: Todo?,
              properties: Set<TaskPropertyKey>) -> some View {
      let r = preview ?? slot
      // Crossing the source card cannot insert anything. Expanding it here
      // starts a spring that can still be moving when the next card is dropped.
      let gap = targetedCardID == slot.id && preview == nil
        && !DragSessionCoordinator.shared.activeTaskIDSet.contains(slot.id)
      return standardCard(r, slot: slot, within: cards, column: c, properties: properties, gap: gap)
      .haruSpatialStringDrop { values, _ in
        let dropped = w.droppedTasks(from: values)
        guard !dropped.isEmpty,
          let index = cards.firstIndex(where: { $0.id == slot.id })
        else {
          DragSessionCoordinator.shared.endDrag(committed: false)
          return false
        }
        let ok: Bool
        if dropped.count == 1, let task = dropped.first, cards.contains(where: { $0.id == task.id }) {
          ok = move(task, within: cards, column: c.id, to: index)
        } else {
          ok = dropTasks(dropped, into: c)
        }
        DragSessionCoordinator.shared.endDrag(committed: ok)
        return ok
      } isTargeted: { targeted in
        if targeted {
          targetedCardID = slot.id
        } else if targetedCardID == slot.id {
          targetedCardID = nil
        }
      }
    }
  }
#endif
