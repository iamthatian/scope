#if TASKS
  import SwiftUI
  import UniformTypeIdentifiers
  #if os(macOS)
    import AppKit
  #endif

  // MARK: - Subtask Display Preferences (Persisted separately from main task list)

  enum SubtaskOrdering: String, CaseIterable, Codable {
    case manual
    case priority
    case dueDate
    case title
    case modified

    var title: String {
      switch self {
      case .manual: String(localized: "Manual")
      case .priority: String(localized: "Priority")
      case .dueDate: String(localized: "Due date")
      case .title: String(localized: "Title")
      case .modified: String(localized: "Modified")
      }
    }
  }

  enum SubtaskCompletedVisibility: String, CaseIterable, Codable {
    case showAll
    case hideCompleted
    case incompleteFirst

    var title: String {
      switch self {
      case .showAll: String(localized: "Show all")
      case .hideCompleted: String(localized: "Hide completed")
      case .incompleteFirst: String(localized: "Incomplete first")
      }
    }
  }

  struct SubtaskDisplayPreferences: Codable, Equatable {
    static let storageKey = "haru.tasks.subtaskDisplayPreferences"

    static let configurableKeys: [TaskPropertyKey] = [
      .priority, .identifier, .labels, .date, .estimate, .project, .blocked, .subtasks,
    ]

    var ordering: SubtaskOrdering = .manual
    var completed: SubtaskCompletedVisibility = .showAll
    var nested: Bool = true
    var visiblePropertyRawValues: [String] = [
      TaskPropertyKey.priority.rawValue,
      TaskPropertyKey.date.rawValue,
      TaskPropertyKey.subtasks.rawValue,
    ]

    var visibleProperties: Set<TaskPropertyKey> {
      get {
        TaskPropertyKey.migrated(Set(visiblePropertyRawValues))
      }
      set { visiblePropertyRawValues = newValue.map(\.rawValue).sorted() }
    }

    static func load() -> SubtaskDisplayPreferences {
      guard let data = UserDefaults.standard.data(forKey: storageKey),
        let decoded = try? JSONDecoder().decode(SubtaskDisplayPreferences.self, from: data)
      else {
        return SubtaskDisplayPreferences()
      }
      return decoded
    }

    func save() {
      if let data = try? JSONEncoder().encode(self) {
        UserDefaults.standard.set(data, forKey: Self.storageKey)
      }
    }
  }

  // MARK: - Subtask Display Preferences Popover

  private struct SubtaskDisplayPopover: View {
    @Binding var prefs: SubtaskDisplayPreferences

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        HaruPropertyRow(label: "Ordering", labelWidth: 86) {
          HaruSelect(
            label: "Ordering",
            selection: prefs.ordering,
            options: SubtaskOrdering.allCases.map { HaruSelectionOption(id: $0, title: $0.title) },
            variant: .subtle,
            scale: .compact,
            popoverID: "subtasks-display-ordering",
            expand: true,
            allowNesting: true
          ) { prefs.ordering = $0 }
        }

        HaruPropertyRow(label: "Completed", labelWidth: 86) {
          HaruSelect(
            label: "Completed tasks",
            selection: prefs.completed,
            options: SubtaskCompletedVisibility.allCases.map {
              HaruSelectionOption(id: $0, title: $0.title)
            },
            variant: .subtle,
            scale: .compact,
            popoverID: "subtasks-display-completed",
            expand: true,
            allowNesting: true
          ) { prefs.completed = $0 }
        }

        NativePanel("Nested subtasks", isOn: $prefs.nested)
          .font(HaruTypography.compactControl)
          .toggleStyle(.switch)
          .controlSize(.mini)

        Divider().overlay(HaruColors.borderSubtle)

        TaskPropertyVisibility(
          title: "Display properties",
          selection: $prefs.visibleProperties,
          keys: SubtaskDisplayPreferences.configurableKeys
        )
      }
      .padding(12)
      .frame(width: 286)
      .environment(\.nativeInspectorControls, true)
    }
  }

  // MARK: - Embedded Subtask Tree Node

  private struct SubtaskDisplayNode: Identifiable {
    let task: Todo
    let depth: Int
    let directDone: Int
    let directTotal: Int
    let isExpanded: Bool
    var id: UUID { task.id }
    var hasChildren: Bool { directTotal > 0 }
  }

  // MARK: - Embedded Subtask List Section (Shared macOS + iOS)

  struct TaskSubtasksSection: View {
    @ObservedObject var w: TaskList
    let row: Todo
    let open: (Todo) -> Void

    @SwiftUI.State private var prefs = SubtaskDisplayPreferences.load()
    @SwiftUI.State private var isSectionExpanded = true
    @SwiftUI.State private var expandedSubtasks: Set<UUID> = []
    @SwiftUI.State private var showDisplayPopover = false
    @SwiftUI.State private var quickAddActive = false
    @SwiftUI.State private var quickAddTargetParentID: UUID?
    @SwiftUI.State private var quickAddText = ""
    @SwiftUI.State private var quickAddFocusNonce = 0
    @SwiftUI.State private var pendingMultilineTitles: [String] = []
    @SwiftUI.State private var draggingID: UUID?
    @SwiftUI.State private var dropTargetID: UUID?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let maxNestedDepth = 2 // 3 displayed nested levels: 0, 1, 2

    private var childrenByParent: [String: [Todo]] {
      var grouped: [String: [Todo]] = [:]
      for item in w.items where !item.trashed {
        if let pid = item.parentID {
          grouped[pid, default: []].append(item)
        }
      }
      return grouped
    }

    private func sortSiblings(_ tasks: [Todo]) -> [Todo] {
      let baseSorted: [Todo] = switch prefs.ordering {
      case .manual:
        tasks.sorted { ($0.position ?? Int.max, $0.name) < ($1.position ?? Int.max, $1.name) }
      case .priority:
        tasks.sorted {
          let p0 = $0.priority ?? 0
          let p1 = $1.priority ?? 0
          if p0 != p1 { return p0 > p1 }
          return ($0.position ?? Int.max, $0.name) < ($1.position ?? Int.max, $1.name)
        }
      case .dueDate:
        tasks.sorted {
          switch ($0.date, $1.date) {
          case let (d0?, d1?):
            if d0 != d1 { return d0 < d1 }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
          case (_?, nil): return true
          case (nil, _?): return false
          case (nil, nil): return ($0.position ?? Int.max, $0.name) < ($1.position ?? Int.max, $1.name)
          }
        }
      case .title:
        tasks.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
      case .modified:
        tasks.sorted { $0.modified > $1.modified }
      }

      switch prefs.completed {
      case .showAll:
        return baseSorted
      case .hideCompleted:
        return baseSorted.filter { $0.completed == nil && $0.canceled == nil }
      case .incompleteFirst:
        let openTasks = baseSorted.filter { $0.completed == nil && $0.canceled == nil }
        let closedTasks = baseSorted.filter { $0.completed != nil || $0.canceled != nil }
        return openTasks + closedTasks
      }
    }

    private func buildDisplayNodes(from grouped: [String: [Todo]]) -> [SubtaskDisplayNode] {
      var result: [SubtaskDisplayNode] = []
      var visited = Set<UUID>([row.id])

      func appendChildren(of parentID: UUID, depth: Int) {
        let rawChildren = grouped[parentID.uuidString] ?? []
        let sorted = sortSiblings(rawChildren)
        for child in sorted {
          guard visited.insert(child.id).inserted else { continue }
          let grandChildren = grouped[child.id.uuidString] ?? []
          let doneCount = grandChildren.filter { $0.completed != nil }.count
          let expanded = prefs.nested && depth < maxNestedDepth && expandedSubtasks.contains(child.id)
          result.append(
            SubtaskDisplayNode(
              task: child,
              depth: depth,
              directDone: doneCount,
              directTotal: grandChildren.count,
              isExpanded: expanded
            )
          )
          if expanded {
            appendChildren(of: child.id, depth: depth + 1)
          }
        }
      }

      appendChildren(of: row.id, depth: 0)
      return result
    }

    private var activeQuickAddParent: Todo {
      if let targetID = quickAddTargetParentID, let target = w.item(targetID), !target.trashed {
        return target
      }
      return row
    }

    var body: some View {
      let grouped = childrenByParent
      let directChildren = grouped[row.id.uuidString] ?? []
      let directDone = directChildren.filter { $0.completed != nil }.count
      let nodes = isSectionExpanded ? buildDisplayNodes(from: grouped) : []
      let visibleTasks = nodes.map(\.task)
      let expandedComposerActive = w.inlineSubtaskComposer.isActive(for: row.id, surface: .detail)

      VStack(alignment: .leading, spacing: 6) {
        // Header row (disclosure chevron, title, direct count, display options, quick add)
        HStack(spacing: 6) {
          Button {
            withAnimation(HaruMotion.taskChange(reduceMotion: reduceMotion)) {
              isSectionExpanded.toggle()
            }
          } label: {
            HStack(spacing: 6) {
              Image(systemName: "arrowtriangle.right.fill")
                .font(.system(size: 8))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(isSectionExpanded ? 90 : 0))
                .frame(width: 12, height: 12)
              Text("Subtasks")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
              if !directChildren.isEmpty {
                Text("\(directDone)/\(directChildren.count)")
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(.tertiary)
              }
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(isSectionExpanded ? "Collapse subtasks" : "Expand subtasks")

          Spacer(minLength: 0)

          if !directChildren.isEmpty {
            Button {
              showDisplayPopover.toggle()
            } label: {
              Image(systemName: "slider.horizontal.3")
                .font(.system(size: 12))
                .foregroundStyle(showDisplayPopover ? Kind.tasks.tint : .secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .haruTooltip(String(localized: "Subtask display options"))
            .accessibilityLabel("Subtask display options")
            .haruAnchoredPopover(
              id: "subtask-display-\(row.id)",
              isPresented: $showDisplayPopover,
              edge: .bottom
            ) {
              SubtaskDisplayPopover(prefs: $prefs)
            }
          }

          if !row.trashed {
            Button {
              startQuickAdd(for: row.id)
            } label: {
              Image(systemName: "plus")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .haruTooltip(String(localized: "Add subtask"))
            .accessibilityLabel("Add subtask")
          }
        }

        if isSectionExpanded {
          if !nodes.isEmpty {
            let subtaskScope = DropPresentationID(paneID: ObjectIdentifier(w), surface: "subtasks:\(row.id.uuidString)")
            VStack(alignment: .leading, spacing: 1) {
              ForEach(nodes) { node in
                let suppressed = DragSessionCoordinator.shared.isSourceSuppressed(node.id, in: subtaskScope)
                VStack(alignment: .leading, spacing: 1) {
                  if dropTargetID == node.id {
                    DropInsertionGapView(
                      indentLevel: node.depth,
                      leadingBase: 8,
                      height: DragSessionCoordinator.shared.draggedItemHeight ?? 28
                    )
                  }
                  EmbeddedSubtaskRow(
                    w: w,
                    node: node,
                    visibleTasks: visibleTasks,
                    prefs: prefs,
                    maxNestedDepth: maxNestedDepth,
                    isDropTarget: false,
                    open: open,
                    onToggleExpand: {
                      withAnimation(HaruMotion.taskChange(reduceMotion: reduceMotion)) {
                        if expandedSubtasks.contains(node.id) {
                          expandedSubtasks.remove(node.id)
                        } else {
                          expandedSubtasks.insert(node.id)
                        }
                      }
                    },
                    onAddNestedSubtask: {
                      expandedSubtasks.insert(node.id)
                      startQuickAdd(for: node.id)
                    }
                  )
                  .if(prefs.ordering == .manual && !row.trashed) { view in
                    view
                      .sourceDragSource(
                        payload: { node.task.referenceText },
                        onBegin: { size in
                          draggingID = node.id
                          DragSessionCoordinator.shared.beginTaskDrag(
                            ids: [node.id],
                            itemHeight: size.height,
                            itemWidth: size.width,
                            sourceKind: .listRow,
                            sourceScope: subtaskScope
                          )
                        },
                        onEnd: { committed in
                          draggingID = nil
                          dropTargetID = nil
                          DragSessionCoordinator.shared.endDrag(committed: committed)
                        },
                        preview: { size in
                          CalendarUnscheduledTaskPreview(name: node.task.name, showsBlockButton: false, measured: size)
                        }
                      )
                      .haruSpatialStringDrop(
                        { values, _ in
                          defer {
                            draggingID = nil
                            dropTargetID = nil
                          }
                          let sourceTask: Todo? = draggingID.flatMap { w.item($0) }
                            ?? w.droppedTasks(from: values).first
                          guard let sourceTask, sourceTask.id != node.id else { return false }
                          let ok = w.reorderSubtask(sourceTask, relativeTo: node.task, reparent: false)
                          if DragSessionCoordinator.shared.localPayload == nil {
                            DragSessionCoordinator.shared.endDrag(committed: ok)
                          }
                          return ok
                        },
                        isTargeted: { targeted in
                          withAnimation(reduceMotion ? nil : DragDropTuning.displacementSpring) {
                            if targeted {
                              dropTargetID = node.id
                            } else if dropTargetID == node.id {
                              dropTargetID = nil
                            }
                          }
                        },
                        validate: {
                          let active = DragSessionCoordinator.shared.activeTaskIDs
                          return active.isEmpty || !active.contains(node.id)
                        }
                      )
                  }
                  .frame(height: suppressed ? 0 : nil)
                  .clipped()
                  .opacity(suppressed ? 0 : 1)
                }
                .transition(.offset(y: -6).combined(with: .opacity))
              }
            }
            .transition(.offset(y: -6).combined(with: .opacity))
            .animation(reduceMotion ? nil : DragDropTuning.displacementSpring, value: dropTargetID)
          }

          // Expanded creation mode (full composer)
          InlineSubtaskComposer(
            w: w,
            coordinator: w.inlineSubtaskComposer,
            parentID: row.id,
            surface: .detail
          )

          // Lightweight default inline creation mode
          if quickAddActive && !expandedComposerActive && !row.trashed {
            VStack(alignment: .leading, spacing: 6) {
              if let nestedParentID = quickAddTargetParentID, nestedParentID != row.id,
                let nestedParent = w.item(nestedParentID)
              {
                HStack(spacing: 4) {
                  Text("Subtask of \(nestedParent.name)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                  Button {
                    quickAddTargetParentID = row.id
                  } label: {
                    Image(systemName: "xmark.circle.fill")
                      .font(.caption2)
                      .foregroundStyle(.tertiary)
                  }
                  .buttonStyle(.plain)
                }
                .padding(.leading, 24)
              }

              InlineQuickSubtaskField(
                w: w,
                parent: activeQuickAddParent,
                text: $quickAddText,
                focusNonce: quickAddFocusNonce,
                placeholder: String(localized: "Subtask title"),
                onSubmitAndContinue: { ctx in commitQuickAdd(keepOpen: true, overrides: ctx) },
                onSubmitAndExit: { ctx in commitQuickAdd(keepOpen: false, overrides: ctx) },
                onCancel: { cancelQuickAdd() },
                onExpand: { expandQuickAddToFullComposer() },
                onPasteLines: { lines in
                  pendingMultilineTitles = lines
                }
              )

              if !pendingMultilineTitles.isEmpty {
                HStack(spacing: 8) {
                  Text("Create \(pendingMultilineTitles.count) subtasks?")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                  Spacer(minLength: 0)
                  HaruButton("Create \(pendingMultilineTitles.count)") {
                    let titles = pendingMultilineTitles
                    pendingMultilineTitles = []
                    quickAddText = ""
                    _ = w.createQuickSubtasks(titles: titles, parent: activeQuickAddParent)
                    quickAddFocusNonce += 1
                  }
                  .buttonStyle(.haru(.primary, scale: .compact))
                  HaruButton("Keep as one") {
                    quickAddText = pendingMultilineTitles.joined(separator: " ")
                    pendingMultilineTitles = []
                    quickAddFocusNonce += 1
                  }
                  .buttonStyle(.haru(.secondary, scale: .compact))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(HaruColors.surfaceSelected.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
              }
            }
            .padding(.top, 2)
          }

          if !row.trashed && !quickAddActive && !expandedComposerActive {
            Button {
              startQuickAdd(for: row.id)
            } label: {
              HStack(spacing: 6) {
                #if os(macOS)
                  Color.clear.frame(width: 18, height: 1)
                #endif
                Image(systemName: "plus")
                  .font(.system(size: 11, weight: .medium))
                Text("Add subtask")
                  .font(.callout)
              }
              .foregroundStyle(.secondary)
              .padding(.vertical, 4)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .haruTooltip(String(localized: "Add subtask"))
          }
        }
      }
      .buttonStyle(.plain)
      .onChange(of: prefs) {
        prefs.save()
        reconcileSubtaskSelection(visibleTasks: visibleTasks)
      }
      .onChange(of: isSectionExpanded) {
        reconcileSubtaskSelection(visibleTasks: visibleTasks)
      }
      .onChange(of: expandedSubtasks) {
        reconcileSubtaskSelection(visibleTasks: visibleTasks)
      }
      .onChange(of: row.id) {
        quickAddActive = false
        quickAddText = ""
        quickAddTargetParentID = nil
        pendingMultilineTitles = []
        expandedSubtasks.removeAll()
        if w.selecting { w.endSelection() }
      }
      .onDisappear {
        if w.selecting && w.selected != row.id {
          w.endSelection()
        }
      }
    }

    private func reconcileSubtaskSelection(visibleTasks: [Todo]) {
      guard w.selecting else { return }
      w.reconcileSelection(visibleIDs: Set(visibleTasks.map(\.id)))
    }

    private func startQuickAdd(for parentID: UUID) {
      isSectionExpanded = true
      quickAddTargetParentID = parentID
      quickAddActive = true
      pendingMultilineTitles = []
      quickAddFocusNonce += 1
    }

    private func commitQuickAdd(keepOpen: Bool, overrides: TaskCreationContext? = nil) {
      let trimmed = quickAddText.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.isEmpty {
        if !keepOpen { cancelQuickAdd() }
        return
      }
      let created: Bool
      if var ctx = overrides {
        ctx.origin = .subtask
        ctx.parentId = activeQuickAddParent.id.uuidString
        ctx.projectId = ctx.projectId ?? activeQuickAddParent.collectionID
        created = w.createInlineTask(trimmed, context: ctx)
      } else {
        created = w.createQuickSubtasks(titles: [trimmed], parent: activeQuickAddParent)
      }
      if created {
        quickAddText = ""
        pendingMultilineTitles = []
        if keepOpen {
          quickAddFocusNonce += 1
        } else {
          quickAddActive = false
          quickAddTargetParentID = nil
        }
      }
    }

    private func cancelQuickAdd() {
      quickAddActive = false
      quickAddText = ""
      quickAddTargetParentID = nil
      pendingMultilineTitles = []
    }

    private func expandQuickAddToFullComposer() {
      let draftTitle = quickAddText.trimmingCharacters(in: .whitespacesAndNewlines)
      let targetParent = activeQuickAddParent
      quickAddActive = false
      quickAddText = ""
      quickAddTargetParentID = nil
      pendingMultilineTitles = []
      w.openInlineSubtaskComposer(
        for: targetParent,
        surface: .detail,
        initialTitle: draftTitle.isEmpty ? nil : draftTitle
      )
    }
  }

  // MARK: - Embedded Compact Subtask Row

  private struct EmbeddedSubtaskRow: View {
    @ObservedObject var w: TaskList
    let node: SubtaskDisplayNode
    let visibleTasks: [Todo]
    let prefs: SubtaskDisplayPreferences
    let maxNestedDepth: Int
    let isDropTarget: Bool
    let open: (Todo) -> Void
    let onToggleExpand: () -> Void
    let onAddNestedSubtask: () -> Void

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SwiftUI.State private var disclosureHovered = false
    @FocusState private var disclosureFocused: Bool

    private var child: Todo { node.task }
    private var lifecycle: TaskLifecycleGlyph { w.lifecycleGlyph(for: child) }
    private var isCompleted: Bool { child.completed != nil }
    private var isCanceled: Bool { child.canceled != nil }
    private var isSelected: Bool { w.selecting && w.selection.contains(child.id) }
    private var stage: Stage { w.stage(child) }
    private var isBlocked: Bool { w.plan.blocked.contains(child.id) }

    private var assignedTags: [CollectionRecord] {
      guard let ids = child.tagIDs, !ids.isEmpty else { return [] }
      let byID = Dictionary(uniqueKeysWithValues: w.catalog.groups(.tag).map { ($0.id, $0) })
      return ids.compactMap { byID[$0] }
    }

    private func formatCompactDate(_ date: Date) -> String {
      let cal = Calendar.current
      if cal.isDateInToday(date) { return String(localized: "Today") }
      if cal.isDateInTomorrow(date) { return String(localized: "Tomorrow") }
      if cal.isDateInYesterday(date) { return String(localized: "Yesterday") }
      if cal.isDate(date, equalTo: Date(), toGranularity: .year) {
        return date.formatted(.dateTime.month(.abbreviated).day())
      }
      return date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    private var lifecycleColor: Color {
      switch lifecycle {
      case .completed: Kind.tasks.tint
      case .canceled: HaruColors.statusNeutral
      case .checkbox: .secondary
      case .workflow(let stage): stage.tint
      }
    }

    private var dateColor: Color {
      guard let presentation = child.taskDate else { return .secondary }
      if !isCompleted, !isCanceled, presentation.overdue() {
        return HaruColors.statusOverdue
      }
      if !isCompleted, !isCanceled, Calendar.current.isDateInToday(presentation.due) {
        return Kind.tasks.tint
      }
      return .secondary
    }

    private func disclosureLabel(canToggle: Bool) -> String {
      if canToggle {
        return "\(child.name), \(node.directDone) of \(node.directTotal) subtasks complete, \(node.isExpanded ? "expanded" : "collapsed"). \(node.isExpanded ? "Collapse subtasks" : "Expand subtasks")"
      }
      return "\(child.name), \(node.directDone) of \(node.directTotal) subtasks complete. Open task"
    }

    private func formatDuration(_ mins: Int) -> String {
      if mins >= 60 && mins % 60 == 0 {
        return "\(mins / 60)h"
      }
      return "\(mins)m"
    }

    var body: some View {
      HaruHoverRow(id: "subtask-row-\(child.id.uuidString)") { hovering in
        HStack(spacing: 6) {
          // Reserved selection gutter width so hovering never shifts title horizontally
          #if os(macOS)
            Button {
              w.toggleSelection(child.id, in: visibleTasks)
            } label: {
              Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                .font(.system(size: 13))
                .foregroundStyle(isSelected ? Kind.tasks.tint : .secondary)
                .frame(width: 18, height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hovering || isSelected || voiceOver ? 1 : 0)
            .allowsHitTesting(hovering || isSelected || w.selecting || voiceOver)
            .accessibilityLabel(isSelected ? "Deselect \(child.name)" : "Select \(child.name)")
          #else
            if w.selecting {
              Button {
                w.toggleSelection(child.id, in: visibleTasks)
              } label: {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                  .font(.system(size: 15))
                  .foregroundStyle(isSelected ? Kind.tasks.tint : .secondary)
                  .frame(width: 24, height: 24)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
            }
          #endif

          // Nesting indentation only. Permanent disclosure remains after the title.
          if node.depth > 0 {
            Color.clear.frame(width: CGFloat(node.depth) * TaskRowMetrics.indentation, height: 1)
          }

          if prefs.visibleProperties.contains(.priority) {
            TaskPriorityGlyphView(glyph: TaskPriorityGlyph(priority: child.priority), size: 12)
              .frame(width: 24, height: 22)
              .accessibilityLabel("Priority: \(TaskPriorityGlyph(priority: child.priority).title)")
          }

          // Unified workflow-aware circular state control.
          TaskStateControl(w: w, row: child, size: 15, hitTarget: 22)

          // Task title (opens task detail)
          Button {
            open(child)
          } label: {
            Text(verbatim: child.name)
              .font(.callout)
              .strikethrough(isCompleted || isCanceled, color: .secondary)
              .foregroundStyle(isCompleted || isCanceled ? .secondary : .primary)
              .lineLimit(1)
              .truncationMode(.tail)
              .frame(maxWidth: .infinity, alignment: .leading)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)

          if node.hasChildren {
            let count = "\(node.directDone)/\(node.directTotal)"
            let showsCount = prefs.visibleProperties.contains(.subtasks)
            let showChevron = !showsCount || disclosureHovered || disclosureFocused
            let width = showsCount
              ? TaskDisclosureMetrics.width(for: count) : 24
            let canToggle = prefs.nested && node.depth < maxNestedDepth
            let label = disclosureLabel(canToggle: canToggle)
            Button {
              if canToggle { onToggleExpand() } else { open(child) }
            } label: {
              Group {
                if showChevron {
                  Image(systemName: "arrowtriangle.right.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(node.isExpanded ? 90 : 0))
                } else {
                  Text(verbatim: count)
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.tertiary)
                }
              }
              .frame(width: width, height: 20)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { disclosureHovered = $0 }
            .focused($disclosureFocused)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: showChevron)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: node.isExpanded)
            .accessibilityLabel(label)
            .accessibilityValue(node.isExpanded ? "Expanded" : "Collapsed")
          }

          // Trailing properties driven by SubtaskDisplayPreferences
          trailingProperties
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 4)
        .background(
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(
              isSelected
                ? Kind.tasks.tint.opacity(0.11)
                : hovering ? HaruColors.surfaceSelected.opacity(0.45) : Color.clear
            )
        )
        .overlay(alignment: .top) {
          if isDropTarget {
            Rectangle()
              .fill(Kind.tasks.tint)
              .frame(height: 2)
              .padding(.horizontal, 6)
          }
        }
        .contentShape(Rectangle())
      }
      .haruContextMenu {
        HaruButton("Open", systemImage: "arrow.right") { open(child) }
        HaruButton(
          isCompleted ? "Reopen" : "Complete",
          systemImage: isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle"
        ) {
          w.toggle(child)
        }
        .disabled(isCanceled)
        HaruButton(
          isSelected ? "Deselect" : "Select",
          systemImage: isSelected ? "checkmark.square" : "square"
        ) {
          w.toggleSelection(child.id, in: visibleTasks)
        }
        if !child.trashed {
          HaruButton("Add subtask", systemImage: "plus") { onAddNestedSubtask() }
          Divider()
          HaruButton("Move to…", systemImage: "folder") { w.present(.move, [child]) }
          HaruButton("View connections", systemImage: "arrow.triangle.branch") {
            w.showGraph(child.id)
          }
          .disabled(child.revision == 0)
          Divider()
          HaruButton("Move to Trash", systemImage: "trash", role: .destructive) {
            w.trash(child)
          }
        }
      }
    }

    @ViewBuilder
    private var trailingProperties: some View {
      let visible = prefs.visibleProperties
      HStack(spacing: 7) {
        if visible.contains(.identifier), let identifier = w.catalog.identifier(for: child) {
          Text(verbatim: identifier)
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.tertiary)
        }

        if visible.contains(.blocked), isBlocked {
          Image(systemName: "hand.raised.fill")
            .font(.system(size: 10))
            .foregroundStyle(HaruColors.statusOverdue)
            .haruTooltip(w.blockedTooltipDetail(for: child) ?? String(localized: "Blocked"), placement: .top)
        }

        if visible.contains(.labels), !assignedTags.isEmpty {
          HStack(spacing: 3) {
            ForEach(assignedTags.prefix(2)) { tag in
              TagDot(color: tag.color, size: 6)
            }
          }
        }

        if visible.contains(.project), let pid = child.collectionID {
          Text(verbatim: w.catalog.label(pid))
            .font(.caption)
            .foregroundStyle(.tertiary)
            .lineLimit(1)
        }

        if visible.contains(.estimate), let duration = child.estimate {
          Text(formatDuration(duration))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.tertiary)
        }

        if visible.contains(.date), let presentation = child.taskDate {
          Text(verbatim: presentation.label)
            .font(.caption.monospacedDigit())
            .foregroundStyle(dateColor)
        }
      }
      .fixedSize()
    }
  }

  // MARK: - Lightweight Inline Subtask Creator (macOS + iOS)

  private struct InlineQuickSubtaskField: View {
    @ObservedObject var w: TaskList
    let parent: Todo
    @Binding var text: String
    let focusNonce: Int
    let placeholder: String
    let onSubmitAndContinue: (TaskCreationContext?) -> Void
    let onSubmitAndExit: (TaskCreationContext?) -> Void
    let onCancel: () -> Void
    let onExpand: () -> Void
    let onPasteLines: ([String]) -> Void
    @StateObject private var completion = TaskCompletionController()
    @SwiftUI.State private var pendingContext = TaskCreationContext()
    @SwiftUI.State private var hasPendingContext = false

    private func consumeContext() -> TaskCreationContext? {
      defer {
        pendingContext = TaskCreationContext()
        hasPendingContext = false
        completion.dismiss()
      }
      return hasPendingContext ? pendingContext : nil
    }

    var body: some View {
      HStack(spacing: 6) {
        #if os(macOS)
          Color.clear.frame(width: 18, height: 1)
        #endif
        Image(systemName: "circle")
          .font(.system(size: 15))
          .foregroundStyle(.tertiary)
          .frame(width: 20, height: 22)

        #if os(macOS)
          MacQuickSubtaskTextField(
            text: $text,
            focusNonce: focusNonce,
            placeholder: placeholder,
            completion: completion,
            onReturn: { onSubmitAndContinue(consumeContext()) },
            onCmdReturn: { onSubmitAndExit(consumeContext()) },
            onEscape: {
              completion.dismiss()
              onCancel()
            },
            onPasteLines: onPasteLines
          )
          .frame(height: 22)
        #else
          PopoverField(text: $text, placeholder: placeholder, inline: true, escape: onCancel,
            submit: { onSubmitAndContinue(consumeContext()) })
            .id(focusNonce)
            .onChange(of: text) { _, newValue in
              let lines = newValue
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
              if lines.count > 1 {
                onPasteLines(lines)
              }
            }
        #endif

        NativeChoice(label: "Expand subtask composer", title: "",
          symbol: "arrow.up.left.and.arrow.down.right", action: onExpand)
        .haruTooltip(String(localized: "Expand composer"))
        .accessibilityLabel("Expand subtask composer")

        NativeChoice(label: "Cancel subtask creation", title: "", symbol: "xmark", action: onCancel)
        .haruTooltip(String(localized: "Cancel"))
        .accessibilityLabel("Cancel subtask creation")
      }
      .padding(.vertical, 3)
      .padding(.horizontal, 4)
      .background(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(HaruColors.surfaceSelected.opacity(0.35))
      )
      .onAppear {
        completion.configure(library: w, excludingTaskID: parent.id, enableDuplicates: false) { action in
          TaskCompletionController.prepareAction(
            action, from: pendingContext,
            apply: { context in
              pendingContext = context
              hasPendingContext = context != TaskCreationContext()
            }, in: w)
        }
      }
      .onDisappear { completion.dismiss() }
    }
  }

  #if os(macOS)
    private struct MacQuickSubtaskTextField: NSViewRepresentable {
      @Binding var text: String
      let focusNonce: Int
      let placeholder: String
      let completion: TaskCompletionController
      let onReturn: () -> Void
      let onCmdReturn: () -> Void
      let onEscape: () -> Void
      let onPasteLines: ([String]) -> Void

      func makeCoordinator() -> Coordinator { Coordinator(self) }

      func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.delegate = context.coordinator
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.textColor = .labelColor
        field.placeholderString = placeholder
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setAccessibilityLabel(placeholder)
        context.coordinator.lastFocusNonce = focusNonce
        DispatchQueue.main.async {
          field.window?.makeFirstResponder(field)
        }
        return field
      }

      func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.placeholderString != placeholder {
          nsView.placeholderString = placeholder
        }
        let editor = nsView.currentEditor() as? NSTextView
        let composing = editor?.hasMarkedText() == true
        if !composing && nsView.stringValue != text {
          nsView.stringValue = text
        }
        if context.coordinator.lastFocusNonce != focusNonce {
          context.coordinator.lastFocusNonce = focusNonce
          DispatchQueue.main.async {
            nsView.window?.makeFirstResponder(nsView)
            nsView.currentEditor()?.selectedRange = NSRange(
              location: (nsView.stringValue as NSString).length, length: 0)
          }
        }
      }

      final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: MacQuickSubtaskTextField
        var lastFocusNonce = -1

        init(_ parent: MacQuickSubtaskTextField) {
          self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
          guard let field = obj.object as? NSTextField else { return }
          let value = field.stringValue
          if value.contains("\n") || value.contains("\r") {
            let lines = value
              .components(separatedBy: .newlines)
              .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
              .filter { !$0.isEmpty }
            if lines.count > 1 {
              parent.completion.dismiss()
              parent.text = lines[0]
              field.stringValue = lines[0]
              parent.onPasteLines(lines)
              return
            }
          }
          let editor = field.currentEditor() as? NSTextView
          if editor?.hasMarkedText() != true && parent.text != value {
            parent.text = value
          }
          parent.completion.handleTextFieldChange(field) { [weak self] updated in
            self?.parent.text = updated
          }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
          parent.completion.titleFieldDidEndEditing()
        }

        func control(
          _ control: NSControl,
          textView: NSTextView,
          doCommandBy commandSelector: Selector
        ) -> Bool {
          if textView.hasMarkedText() { return false }
          let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
          switch commandSelector {
          case #selector(NSResponder.moveUp(_:)),
            #selector(NSResponder.moveDown(_:)),
            #selector(NSResponder.insertTab(_:)):
            return parent.completion.handleTextFieldCommand(commandSelector, textView: textView)
          case #selector(NSResponder.insertNewline(_:)),
            #selector(NSResponder.insertLineBreak(_:)):
            if flags.contains(.command) {
              parent.completion.dismiss()
              parent.onCmdReturn()
              return true
            }
            if parent.completion.handleTextFieldCommand(commandSelector, textView: textView) {
              return true
            }
            parent.onReturn()
            return true
          case #selector(NSResponder.cancelOperation(_:)):
            if parent.completion.handleTextFieldCommand(commandSelector, textView: textView) {
              return true
            }
            parent.onEscape()
            return true
          default:
            return false
          }
        }
      }
    }
  #endif

  private extension View {
    @ViewBuilder
    func `if`<Content: View>(_ condition: Bool, transform: (Self) -> Content) -> some View {
      if condition {
        transform(self)
      } else {
        self
      }
    }
  }
#endif
