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
    @PlanningState var dropDestination: TaskDropDestination?
    @PlanningState private var showDisplayPopover = false
    private var dragScope: DropPresentationID {
      DropPresentationID(paneID: ObjectIdentifier(w), surface: "board")
    }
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
      let active = DragSessionCoordinator.shared.activeTaskIDSet
      let destination = dropDestination?.containerID == c.id ? dropDestination : nil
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
              || (w.currentProject.map { w.catalog.effectiveStages(for: $0.id) } ?? Stage.standard).contains(where: {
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
        if list.isEmpty && targetedColumnID != c.id {
          Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 9) {
              if lane == "None" {
                ForEach(list) { r in
                  if let destination, destination.beforeID == r.id {
                    BoardItem { boardPlaceholder() }
                  }
                  BoardItem {
                    card(r.task, within: list, column: c, properties: properties,
                      isSource: active.contains(r.id))
                  }
                  if let destination, destination.beforeID == nil, destination.afterID == r.id {
                    BoardItem { boardPlaceholder() }
                  }
                }
              } else {
                ForEach(groups.keys.sorted(), id: \.self) { group in
                  if !group.isEmpty { Text(group).font(.caption.bold()).foregroundStyle(.secondary) }
                  let cards = groups[group] ?? []
                  ForEach(cards) { r in
                    if let destination, destination.beforeID == r.id {
                      BoardItem { boardPlaceholder() }
                    }
                    BoardItem {
                      card(r.task, within: cards, column: c, properties: properties,
                        isSource: active.contains(r.id))
                    }
                    if let destination, destination.beforeID == nil, destination.afterID == r.id {
                      BoardItem { boardPlaceholder() }
                    }
                  }
                }
              }
              if let destination, destination.beforeID == nil, destination.afterID == nil {
                BoardItem { boardPlaceholder() }
              } else if list.isEmpty && targetedColumnID == c.id {
                RoundedRectangle(cornerRadius: 10).strokeBorder(
                  HaruColors.secondaryTone(opacity: 0.2), style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                ).frame(height: 56).accessibilityLabel("Empty column")
              }
            }
            .animation(reduceMotion ? nil : DragDropTuning.displacementSpring, value: dropDestination)
          }.scrollIndicators(.hidden)
        }
      }
        .clipped()
        .background(HaruColors.primaryTone(opacity: 0.025), in: .rect(cornerRadius: 12))
        .overlay(
          RoundedRectangle(cornerRadius: 12)
            .stroke(Color.clear, lineWidth: 0.75)
        )
        .haruSpatialStringDrop { values, _ in
          let destination = dropDestination?.containerID == c.id
            ? dropDestination! : boardDestination(c)
          let ok = commitBoardDrop(values, to: destination, column: c)
          if DragSessionCoordinator.shared.localPayload == nil {
            DragSessionCoordinator.shared.endDrag(committed: ok)
          }
          return ok
        } isTargeted: { targeted in
          withAnimation(DragSessionCoordinator.shared.activeTaskIDs.isEmpty
            ? HaruMotion.taskFeedback(reduceMotion: reduceMotion) : nil) {
            if targeted {
              targetedColumnID = c.id
              targetedCardID = nil
              dropDestination = boardDestination(c)
            } else if targetedColumnID == c.id, targetedCardID == nil {
              targetedColumnID = nil
              if dropDestination?.containerID == c.id {
                dropDestination = nil
              }
            }
          }
        } validate: {
          let active = DragSessionCoordinator.shared.activeTaskIDs
          // External providers are only readable asynchronously; commit still
          // validates the whole payload. Local drags are preflighted here.
          return active.isEmpty || w.boardCanMove(active, column: c)
        }
    }

    private func boardPlaceholder() -> some View {
      DropInsertionGapView(
        indentLevel: 0,
        leadingBase: 0,
        height: max(56, DragSessionCoordinator.shared.draggedItemHeight ?? 64)
      )
      .padding(.bottom, 6)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }

    private func cardBody(_ r: Todo, stage: Stage?, properties: Set<TaskPropertyKey>) -> some View {
      let closed = r.completed != nil || r.canceled != nil
      let source = TaskInlineProperties(w: w, row: r, properties: properties, columnStage: stage)
      return surface(PhoneBoardCard(source: source) { open(r) }, isClosed: closed)
    }

    private func surface<Content: View>(_ content: Content, isClosed: Bool) -> some View {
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
      properties: Set<TaskPropertyKey>, isSource: Bool) -> some View {
      SourceSizedDragSource(
        payload: { slot.referenceText },
        onBegin: { size in
          DragSessionCoordinator.shared.beginTaskDrag(ids: [slot.id],
            itemHeight: size.height, itemWidth: size.width, sourceKind: .boardCard,
            sourceScope: dragScope)
        },
        onEnd: { DragSessionCoordinator.shared.endDrag(committed: $0) },
        preview: { size in
          // The floating card is the same board card (properties, subtasks,
          // priority and lifecycle state), not a compact title pill.
          cardBody(r, stage: c.stage, properties: properties)
            .frame(width: size.width > 1 ? size.width : nil,
              height: size.height > 1 ? size.height : nil, alignment: .topLeading)
            .clipped()
        }
      ) {
        cardBody(r, stage: c.stage, properties: properties)
      }
      .haruContextMenu { actions(r, within: cards, column: c) }
      // Keep the dragged card mounted as the UIKit drag source but remove
      // its footprint from the layout while the gesture is active.
      .frame(height: isSource ? 0 : nil)
      .clipped()
      .opacity(isSource ? 0 : 1)
    }

    func card(_ slot: Todo, within cards: [BoardSlot], column c: Column,
              properties: Set<TaskPropertyKey>, isSource: Bool) -> some View {
      standardCard(slot, slot: slot, within: cards, column: c, properties: properties, isSource: isSource)
      .haruSpatialStringDrop { values, _ in
        let destination = boardDestination(c, beforeCardID: slot.id)
        let ok = commitBoardDrop(values, to: destination, column: c)
        if DragSessionCoordinator.shared.localPayload == nil {
          DragSessionCoordinator.shared.endDrag(committed: ok)
        }
        return ok
      } isTargeted: { targeted in
        if DragSessionCoordinator.shared.activeTaskIDSet.contains(slot.id) { return }
        if targeted {
          targetedCardID = slot.id
          targetedColumnID = c.id
          dropDestination = boardDestination(c, beforeCardID: slot.id)
        } else if targetedCardID == slot.id {
          targetedCardID = nil
          if dropDestination?.containerID == c.id {
            dropDestination = nil
          }
        }
      }
    }
  }
#endif
