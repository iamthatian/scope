import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
import Combine
#endif

struct TaskNavigationAppearance {
  let symbol: String
  let color: Color

  static let calendar = TaskNavigationAppearance(symbol: "calendar", color: HaruColors.navCalendar)
  static let projects = TaskNavigationAppearance(symbol: "folder.fill", color: HaruColors.navProjects)
  static let history = TaskNavigationAppearance(symbol: "book.closed.fill", color: HaruColors.navHistory)
  static let trash = TaskNavigationAppearance(symbol: "trash.fill", color: HaruColors.navTrash)
}

extension Scope {
  var navigationAppearance: TaskNavigationAppearance {
    switch self {
    case .inbox: .init(symbol: "tray.fill", color: HaruColors.navInbox)
    case .today: .init(symbol: "sun.max.fill", color: HaruColors.navToday)
    case .upcoming: .init(symbol: "clock.fill", color: HaruColors.navUpcoming)
    case .all: .init(symbol: "square.stack.fill", color: HaruColors.navAllTasks)
    case .habits, .habitHistory: .init(symbol: "repeat.circle.fill", color: HaruColors.navHabits)
    case .sessionHistory: .init(symbol: "timer", color: HaruColors.navHistory)
    case .done: .init(symbol: "checkmark.circle.fill", color: HaruColors.statusDone)
    case .canceled: .init(symbol: "xmark.circle.fill", color: HaruColors.statusNeutral)
    case .trash: .trash
    }
  }

  var icon: String { navigationAppearance.symbol }
  var color: Color { navigationAppearance.color }
}
private struct SidebarResizeHandle: View {
  @Binding var width: Double
  let minWidth: CGFloat
  let maxWidth: CGFloat
  @SwiftUI.State private var dragStartWidth: CGFloat?
  @SwiftUI.State private var hovering = false

  var body: some View {
    Rectangle()
      .fill(hovering || dragStartWidth != nil ? Kind.tasks.tint.opacity(0.4) : HaruColors.divider)
      .frame(width: hovering || dragStartWidth != nil ? 2 : 1)
      .frame(width: 5)
      .frame(maxHeight: .infinity)
      .contentShape(Rectangle())
      .onHover { inside in
        hovering = inside
        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
      }
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
          .onChanged { value in
            if dragStartWidth == nil { dragStartWidth = CGFloat(width) }
            let start = dragStartWidth ?? CGFloat(width)
            width = Double(min(maxWidth, max(minWidth, start + value.translation.width)))
          }
          .onEnded { _ in dragStartWidth = nil }
      )
      .padding(.horizontal, -2)
  }
}

struct Product: View {
  static let kind = Kind.tasks
  static let width: CGFloat = 1020
  @ObservedObject var w: AppModel
  private var owner: TaskList { w.sourceLibrary as? TaskList ?? w }
  private var isSecondary: Bool { w.sourceLibrary != nil }
  @Environment(\.layoutDirection) private var layoutDirection
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @StateObject private var calendar = AppleCalendar()
  // Tasks has one main Window. Keep its local layout even when macOS
  // discards scene restoration data on quit.
  @AppStorage("TaskSplit.v2") private var savedSplit: Data?
  @AppStorage("TaskSplitFraction") private var splitFraction = 0.5
  private struct SplitState: Codable, Equatable {
    let left: TaskList.PaneRestoration
    let right: TaskList.PaneRestoration
    let rightActive: Bool
  }
  private var splitState: SplitState? {
    guard let second = w.secondPane else { return nil }
    return SplitState(left: w.paneRestoration, right: second.paneRestoration, rightActive: w.secondaryActive)
  }
  @SwiftUI.State private var resumedSplit = false
  @SwiftUI.State private var paneID = UUID()
  @AppStorage("TaskSidebarVisible") private var sidebar = true
  @AppStorage("TaskSidebarWidth") private var sidebarWidth: Double = HaruMetrics.navigationWidth
  @SwiftUI.State private var editingSummary: String?
  @SwiftUI.State private var creatingProject = false
  @SwiftUI.State private var showNewListSheet = false
  @SwiftUI.State private var newListParentID: String?
  @SwiftUI.State private var appearanceList: CollectionRecord?
  @SwiftUI.State private var movingList: CollectionRecord?
  @SwiftUI.State private var deletingParentList: CollectionRecord?
  @SwiftUI.State private var renameTarget: ListRenameTarget?
  @SwiftUI.State private var deletingProject: CollectionRecord?
  @SwiftUI.State private var showFilterPopover = false
  @SwiftUI.State private var habitAnchor = Date()
  private var viewTitle: String {
    if w.paneLayout == .projects { return String(localized: "Projects") }
    if w.namedView == "calendar" && w.paneLayout == .calendar { return String(localized: "Calendar") }
    if let drilldown = w.attentionDrilldown { return drilldown.rawValue }
    if w.isHistory { return "History" }
    if let project = w.currentProject { return project.name }
    return w.group.isEmpty ? w.scope.label : w.catalog.label(w.group)
  }
  private var hasSelectionBar: Bool {
    w.scope != .trash && w.selecting && !w.selection.isEmpty
  }

  private struct SelectionDock: View {
    @ObservedObject var w: TaskList
    let trashBar: AnyView?

    var body: some View {
      FloatingPaneDock(
        selectionActive: trashBar != nil || (w.scope != .trash && w.selecting && !w.selection.isEmpty),
        activityActive: false,
        selectionBar: {
          if let trashBar {
            trashBar
          } else {
            BatchBar(w: w, embeddedInDock: true)
          }
        },
        activityBar: { EmptyView() }
      )
    }
  }

  private func sidebarTopControls(visible: Bool, compact: Bool, needsRoom: Bool) -> some View {
    let w = owner.activePane
    return WindowChrome.LeadingGroup(
      sidebarVisible: visible,
      onToggleSidebar: {
        if needsRoom && !visible { w.rightSidebarVisible = false }
        sidebar = !visible
      },
      canGoBack: w.canGoBack || w.selected != nil,
      canGoForward: w.canGoForward,
      onBack: compact ? nil : {
        if w.canGoBack {
          w.travel(back: true, in: w.visible)
        } else if w.selected != nil {
          w.highlighted = nil
          w.selected = nil
        }
      },
      onForward: compact ? nil : { w.travel(back: false, in: w.visible) },
      searchActive: w.paletteMode == .search,
      searchLabel: String(localized: "Search tasks"),
      tint: Kind.tasks.tint,
      onSearch: { w.openPalette(.search) }
    )
  }
  @ViewBuilder private var headerUtilities: some View {
    TaskUtilities(w: w, owner: owner)
  }

  @ViewBuilder private func pane(showNavigation: Bool, headerPadding: CGFloat, availableMainAndRight: CGFloat, contentInset: CGFloat) -> some View {
    let habitDays = availableMainAndRight - contentInset < 440 ? 1 : availableMainAndRight - contentInset < 680 ? 3 : 7
    if let habit = w.selectedHabit {
      VStack(spacing: 0) {
        WindowChrome.EdgeRow(
          leadingCollapsed: false,
          center: {
            TaskBreadcrumb(w: w, ancestors: [.habits]) {
              Text(verbatim: habit.name)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(height: 26)
            }
          },
          trailing: {
            HStack(spacing: 2) {
              HabitActions(w: w, record: habit)
              headerUtilities
            }
          })
          .padding(.leading, headerPadding)
        HabitDetail(w: w, record: habit).id(habit.id).contentMargins(.trailing, contentInset, for: .scrollContent)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Paper())
      .taskWorkingSurface(inset: showNavigation || w.rightSidebarVisible)
    } else if let activeTask = w.item(w.selected), !w.selecting {
      TaskDetailView(
        w: w,
        row: activeTask,
        headerPadding: headerPadding,
        paneWidth: availableMainAndRight,
        contentInset: contentInset,
        headerUtilities: {
          headerUtilities
        }
      )
      .id(activeTask.id)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Paper())
      .taskWorkingSurface(inset: showNavigation || w.rightSidebarVisible)
    } else {
      VStack(alignment: .leading, spacing: 0) {
        if w.paneLayout == .list && w.graphFocus == nil && !w.isHabitScope && w.scope != .trash {
          Color.clear.frame(height: 44)
        } else {
        // Minimal edge-anchored window chrome — no background, no connecting bar, no divider.
        WindowChrome.EdgeRow(
          leadingCollapsed: false,
          center: {
            HStack(spacing: 6) {
              if let root = w.item(w.graphFocus) {
                TaskBreadcrumb(w: w, ancestors: w.ownership(of: root)) {
                  Text("Connections")
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .frame(height: 26)
                }
              } else if let project = w.currentProject, w.scope != .trash, w.paneLayout != .projects,
                w.attentionDrilldown == nil, !w.isHistory
              {
                TaskBreadcrumb(w: w, ancestors: w.catalog.listAncestors(of: project.id).map(TaskCrumb.list)) {
                  HaruActionPopover {
                    listActions(for: project, from: .title(project.id))
                    if w.paneLayout != .overview {
                      HaruButton("Open overview", systemImage: "doc.text") { w.layout = .overview }
                    }
                    if w.paneLayout != .overview && (project.planning?.summary ?? "").isEmpty {
                      HaruButton("Add description", systemImage: "text.alignleft") { editingSummary = project.id }
                    }
                  } label: {
                    ProjectTitleLabel(project: project)
                  }
                  .accessibilityLabel(Text(verbatim: project.name))
                  .accessibilityHint("List actions")
                  .listRenameOverlay(w: w, list: project, target: .title(project.id), selection: $renameTarget)
                  .id(project.id)
                  .disabled(project.revision == 0)
                }
              } else {
                HaruTruncatedText(viewTitle, font: .system(size: 13, weight: .medium))
                  .padding(.horizontal, 6)
                  .frame(height: 26)
              }
              if w.graphFocus == nil && !w.isHabitScope { TaskViewSelector(w: w) }
            }
          },
          trailing: {
            let compact = availableMainAndRight < 650
            HStack(spacing: 2) {
              if w.attentionDrilldown != nil {
                Button {
                  w.attentionDrilldown = nil
                } label: {
                  Label("Clear filter", systemImage: "xmark.circle")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .haruToolPill()
                }
                .haruTooltip("Clear filter")
                .buttonStyle(.plain)
              }
              if w.graphFocus == nil {
              if w.scope == .habits {
                HabitWeekControls(anchor: $habitAnchor, count: habitDays)
              } else if w.isHistory {
                HStack(spacing: 8) {
                  HaruSegmentedTabs(
                    items: [
                      .init(Scope.done, title: "Completed"),
                      .init(Scope.canceled, title: "Canceled"),
                      .init(Scope.habitHistory, title: "Habits"),
                      .init(Scope.sessionHistory, title: "Sessions"),
                    ],
                    selection: Binding(
                      get: { w.scope },
                      set: { w.browse($0) }
                    )
                  )
                  Button {
                    w.show(.review)
                  } label: {
                    Label("Review", systemImage: "chart.bar.doc.horizontal")
                      .font(.system(size: 12.5, weight: .medium))
                      .padding(.horizontal, 10)
                      .padding(.vertical, 5)
                      .background(HaruColors.primaryTone(opacity: 0.06), in: RoundedRectangle(cornerRadius: 7))
                  }
                  .buttonStyle(.plain)
                  .foregroundStyle(.secondary)
                  .haruTooltip("Open weekly review")
                }
              } else if w.scope != .trash && w.paneLayout != .projects {
                HStack(spacing: 0) {
                  TaskLayoutPicker(w: w, compact: compact).fixedSize()
                  if w.paneLayout != .overview {
                    TaskFilterButton(w: w, showFilterPopover: $showFilterPopover)
                    .background {
                      TaskWindowKeyMonitor { event, modifiers in
                        guard w.ownsKeyboard, event.charactersIgnoringModifiers?.lowercased() == "f",
                          modifiers.isEmpty || modifiers == .shift, !showFilterPopover,
                          w.paletteMode == nil, w.panel == nil, w.editingRowID == nil,
                          !w.composer.isPresented, !w.inlineSubtaskComposer.isPresented
                        else { return false }
                        w.pendingChord = nil
                        if modifiers == .shift { w.clearFilterCriteria() }
                        else { showFilterPopover = true }
                        return true
                      }
                    }
                    .padding(.leading, 2)
                  }
                  if w.paneLayout == .timeline { ScheduleDisplay(w: w).padding(.leading, 2) }
                }
              }
            }
            }
            .labelStyle(.iconOnly)
            if w.viewSearchActive {
              HaruCollectionSearchBar(
                query: $w.viewSearchQuery,
                matchCount: w.viewSearchMatchCount,
                focusNonce: w.viewSearchFocusNonce,
                placeholder: "Find in view…",
                tint: Kind.tasks.tint,
                width: min(204, max(140, availableMainAndRight * 0.34)),
                onCommand: { action in w.handleViewSearchCommand(action) },
                onClose: { w.closeViewSearch() }
              )
            }
            headerUtilities
          }
        )
        .padding(.leading, headerPadding)
        }

        Group {
        if w.scope == .trash && w.group.isEmpty && w.graphFocus == nil {
          HaruTrashView(library: w, usesWindowDock: true, contentInset: contentInset)
        } else {
        if let project = w.currentProject, w.paneLayout != .overview, w.graphFocus == nil,
          editingSummary == project.id || !(project.planning?.summary ?? "").isEmpty {
          Group {
            if project.summaryEmbeds?.isEmpty == false || (project.planning?.summary.count ?? 0) > 240 {
              Button {
                w.layout = .overview
              } label: {
                HStack {
                  Image(systemName: "doc.text")
                  let excerpt = (project.planning?.summary ?? "").replacingOccurrences(of: "\u{fffc}", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                  Text(excerpt.isEmpty ? String(localized: "Open description") : excerpt).lineLimit(2)
                  Image(systemName: "chevron.right").font(.caption)
                }.foregroundStyle(.secondary)
              }
              .buttonStyle(.plain).padding(.horizontal, 24).padding(.bottom, 6)
            } else {
              ProjectDescriptionEditor(w: w, project: project)
                .id(project.id).padding(.horizontal, 24).padding(.bottom, 6)
            }
          }.padding(.trailing, contentInset)
        }

        // Content Area — layout adapts per view without moving the chrome above.
        Group {
          if let root = w.item(w.graphFocus) {
            HaruGraphView(w: w, projection: .all, focus: root.id, embeddedOpen: { w.selected = $0.id })
              .id(root.id)
          } else if w.scope == .habits {
            HabitTracker(w: w, anchor: $habitAnchor, count: habitDays)
              .contentMargins(.trailing, contentInset, for: .scrollContent)
          } else if w.scope == .habitHistory {
            HabitHistory(w: w)
              .contentMargins(.trailing, contentInset, for: .scrollContent)
          } else if w.scope == .sessionHistory {
            SessionHistory(w: w)
              .contentMargins(.trailing, contentInset, for: .scrollContent)
          } else if w.paneLayout == .calendar {
            CalendarPanel(w: w, calendar: calendar, embedded: true)
          } else if w.paneLayout == .projects {
            ProjectPortfolio(w: w)
              .padding(.leading, 20)
              .padding(.trailing, contentInset > 0 ? 0 : 20)
              .padding(.bottom, 16)
          } else if w.paneLayout == .overview, let project = w.currentProject, w.scope != .trash {
            ProjectOverviewCanvas(w: w, project: project)
              .id(project.id)
              .contentMargins(.leading, 20, for: .scrollContent)
              .contentMargins(.trailing, contentInset + 20, for: .scrollContent)
              .padding(.bottom, 16)
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          } else if let mode = w.paneLayout.reviewMode, w.scope != .trash && !w.isHistory {
            TaskReview(
              w: w, mode: mode, matrixMargin: 20,
              embeddedOpen: { task in
                w.highlighted = nil
                w.selected = task.id
              }
            )
            .id(w.viewKey + "." + w.paneLayout.rawValue)
            .padding(.leading, w.paneLayout == .graph ? 0 : 20)
            .padding(.bottom, w.paneLayout == .graph ? 0 : 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          } else {
            // The chrome reports only its available rectangle. The window
            // owns the controls, rendering, input and lifetime of each pane.
            Color.clear
              .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("taskWorkspace")) } action: { rect in
                w.taskWindow?.place(w, in: rect, owner: paneID)
              }
              .onDisappear { w.taskWindow?.remove(w, owner: paneID) }
          }
        }
        }
        }
        .environment(\.taskInspectorInset, contentInset)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(
        Color.clear
          .contentShape(Rectangle())
          .onTapGesture {
            if w.selecting { w.endSelection() }
            w.highlighted = nil
          }
      )
      .onChange(of: w.searchActive) {
        if w.searchActive && w.selecting { w.endSelection() }
      }
      .onChange(of: w.editingRowID) {
        if w.editingRowID != nil && w.selecting { w.endSelection() }
      }
      .taskWorkingSurface(inset: showNavigation || w.rightSidebarVisible)
    }
  }

  private func navigation() -> some View {
    let w = owner.activePane
    return VStack(alignment: .leading, spacing: 0) {
      Color.clear.frame(height: WindowChrome.barHeight).windowDragBackground()
      TaskSidebarOutline(composer: w.composer) { presented in
        SidebarOutline(items: navigationItems(composerPresented: presented), spacing: 2, inset: 12)
      }
      VStack(alignment: .leading, spacing: 2) {
        HaruColors.divider.frame(height: 1).padding(.bottom, 6).padding(.horizontal, 6)
        SidebarFooter("History", icon: TaskNavigationAppearance.history.symbol, style: .task,
          tint: Kind.tasks.tint, iconTint: TaskNavigationAppearance.history.color,
          tooltip: "Drop tasks here to mark them complete", selected: w.isHistory, drop: completeDroppedTasks) {
          if !w.isHistory { w.browse(.done) }
        }
        SidebarFooter("Trash", icon: TaskNavigationAppearance.trash.symbol, style: .task,
          tint: Kind.tasks.tint, iconTint: TaskNavigationAppearance.trash.color,
          tooltip: "Drop tasks here to move them to Trash",
          selected: w.scope == .trash && w.group.isEmpty, drop: trashDroppedTasks) {
          w.browse(.trash)
        }
      }
      .padding(.horizontal, 12)
      .padding(.bottom, 12)
    }
      .background(Paper(sidebar: true))
  }

  private func workspace(width mainWidth: CGFloat, showNavigation: Bool, headerPadding: CGFloat) -> some View {
    let inspectorWidth = min(300, max(254, mainWidth - 365))
    let floating = mainWidth < 570
    let direction: CGFloat = layoutDirection == .rightToLeft ? -1 : 1
    let inset = w.rightSidebarVisible && !floating ? inspectorWidth + 24 : 0
    return pane(showNavigation: showNavigation, headerPadding: headerPadding,
           availableMainAndRight: mainWidth, contentInset: inset)
        .frame(width: mainWidth)
        .overlayPreferenceValue(TaskControlsBottom.self) { bottom in
          GeometryReader { pane in
            let top = bottom.map { pane[$0].y } ?? WindowChrome.barHeight
            TaskSidebarSlide(visible: w.rightSidebarVisible, offset: direction * (inspectorWidth + 28)) {
              Group {
                if w.arrangingTasks && w.paneLayout == .timeline {
                  ScheduleArrangement(w: w)
                } else {
                  TaskDetailsSidebarContent(w: w)
                }
              }
              .frame(width: inspectorWidth)
              .background(HaruColors.surfaceBase)
              .background(.background)
              .overlay(HaruColors.primaryTone(opacity: 0.035).allowsHitTesting(false))
              .clipShape(.rect(cornerRadius: 12))
              .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(HaruColors.borderSubtle).allowsHitTesting(false))
              .shadow(color: .black.opacity(floating ? 0.18 : 0.06), radius: 9, y: 3)
              .frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(width: inspectorWidth)
            .padding(.top, top + 4).padding(.bottom, 16).padding(.trailing, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .allowsHitTesting(w.rightSidebarVisible)
          }
        }
    .clipped()
    .simultaneousGesture(TapGesture().onEnded {
      if owner.secondPane != nil && owner.secondaryActive != isSecondary { owner.secondaryActive = isSecondary }
    })
  }

  var body: some View {
    GeometryReader { geometry in
      let navWidth = min(290, max(210, sidebarWidth))
      let needsRoom = w.secondPane == nil && w.rightSidebarVisible && geometry.size.width < navWidth + 660
      let showNavigation = !isSecondary && sidebar && !needsRoom
      let header = TaskHeaderLayout(windowWidth: geometry.size.width, split: w.secondPane != nil)
      // Keep AppKit's divider and saved width, but commit the document size only once.
      DesktopWorkspace(visible: showNavigation, width: $sidebarWidth, limits: 210...290, animateDivider: false) {
        Paper()
      } content: {
        GeometryReader { area in
          let workspaceWidth = max(1, area.size.width)
          let usable = max(1, workspaceWidth - 1)
          let minimum = min(480, usable / 2)
          let leftWidth = min(usable - minimum, max(minimum, splitFraction * usable))
          HStack(spacing: 0) {
            workspace(width: w.secondPane == nil ? workspaceWidth : leftWidth,
                      showNavigation: showNavigation || isSecondary,
                      headerPadding: isSecondary ? 0 : header.padding(at: geometry.size.width - workspaceWidth))
            if let second = w.secondPane {
              SidebarResizeHandle(
                width: Binding(get: { leftWidth }, set: { splitFraction = $0 / usable }),
                minWidth: minimum, maxWidth: usable - minimum
              )
              .background(HaruColors.borderSubtle)
              .zIndex(1)
              .accessibilityLabel("Resize panes")
              .accessibilityAdjustableAction { direction in
                splitFraction = min(usable - minimum, max(minimum, leftWidth + (direction == .increment ? 24 : -24))) / usable
              }
              AnyView(Product(w: second))
                .taskComposerHost(second)
                .frame(width: usable - leftWidth)
            }
          }
        }
        .overlayPreferenceValue(TrashSelectionBarKey.self) { trashBar in
          SelectionDock(w: w, trashBar: trashBar)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
      }
      .overlay(alignment: .leading) {
        if !isSecondary {
          TaskSidebarSlide(visible: showNavigation, offset: layoutDirection == .rightToLeft ? navWidth : -navWidth,
                           retainContents: true) {
            navigation()
          }
          .frame(width: navWidth)
          .allowsHitTesting(showNavigation)
        }
      }
      // Keep a single set of controls in window coordinates while AppKit moves both columns.
      .overlay(alignment: .topLeading) {
        if !isSecondary {
          sidebarTopControls(visible: showNavigation, compact: header.compact, needsRoom: needsRoom)
            .fixedSize()
            .frame(height: WindowChrome.barHeight)
            .padding(.leading, WindowChrome.trafficLightClearance)
        }
      }
      .onChange(of: w.group) { editingSummary = nil }
      .background {
        Group {
          if !isSecondary {
          HaruButton("Open Calendar") {
            owner.activePane.layout = .calendar
            if owner.activePane.layout == .calendar { owner.activePane.selected = nil }
          }
          .keyboardShortcut("c", modifiers: [.command, .control])
          HaruButton("Open Focus") { w.focusPresented.toggle() }
          .keyboardShortcut("f", modifiers: [.command, .control])
          }
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
      }
    }
    .ignoresSafeArea(.container, edges: .top)
    .frame(minWidth: isSecondary ? 0 : (w.secondPane == nil ? 710 : 960))
    .onAppear {
      TaskSearchWarmup.start()
      guard !isSecondary, !resumedSplit else { return }
      resumedSplit = true
      if w.secondPane == nil, let savedSplit,
        let state = try? JSONDecoder().decode(SplitState.self, from: savedSplit) {
        w.restorePane(state.left)
        w.toggleSplit()
        w.secondPane?.restorePane(state.right)
        w.secondaryActive = state.rightActive
      }
    }
    .onChange(of: splitState) {
      guard !isSecondary, resumedSplit else { return }
      savedSplit = splitState.flatMap { try? JSONEncoder().encode($0) }
    }
    .sheet(item: $w.repeatTask) {
      RepeatEditor(w: w, task: $0).haruTooltipHost()
    }
    .taskPanels(w)
    .sheet(item: $w.review) { TaskReview(w: w, mode: $0).haruTooltipHost() }
    .sheet(item: $w.repeatProject) { group in RepeatEditor(w: w, group: group).haruTooltipHost() }
    .confirmationDialog(
      "Delete “\(deletingProject?.name ?? "List")”?",
      isPresented: Binding(
        get: { deletingProject != nil },
        set: { if !$0 { deletingProject = nil } }
      ),
      titleVisibility: .visible
    ) {
      Button("Move List to Trash", role: .destructive) {
        if let project = deletingProject {
          _ = w.deleteProject(project)
        }
        deletingProject = nil
      }
      Button("Cancel", role: .cancel) { deletingProject = nil }
    } message: {
      let count = deletingProject.map { p in
        w.items.filter { !$0.trashed && $0.collectionID == p.id }.count
      } ?? 0
      if count > 0 {
        Text(
          "This list and its \(count) \(count == 1 ? "task" : "tasks") will be moved to Trash."
        )
      } else {
        Text("This list will be moved to Trash.")
      }
    }
    .sheet(isPresented: $showNewListSheet) {
      NewListSheet(w: w, initialParentID: newListParentID) { created in
        w.browse(group: created.id)
      }.haruTooltipHost()
    }
    .onReceive(NotificationCenter.default.publisher(for: ProjectRequest.notification, object: w)) { note in
      guard let request = note.userInfo?["request"] as? ProjectRequest, let list = w.currentProject else { return }
      switch request {
      case .appearance: appearanceList = list
      case .child: newListParentID = list.id; showNewListSheet = true
      case .move: movingList = list
      case .delete: requestDeleteList(list)
      case .description: editingSummary = list.id
      }
    }
    .sheet(item: $appearanceList) { list in
      ListAppearanceSheet(w: w, list: list).haruTooltipHost()
    }
    .sheet(item: $movingList) { list in
      MoveListSheet(w: w, list: list).haruTooltipHost()
    }
    .sheet(item: $deletingParentList) { list in
      ListSubtreeDispositionSheet(w: w, list: list).haruTooltipHost()
    }
    .sheet(item: $w.listSettingsTarget) { list in
      ListSettingsSheet(w: w, list: list).haruTooltipHost()
    }
  }
  private func requestDeleteList(_ list: CollectionRecord) {
    if !w.catalog.listChildren(of: list.id).isEmpty {
      deletingParentList = list
    } else {
      deletingProject = list
    }
  }
  private func dropOnListsRoot(_ values: [String]) -> Bool {
    var moved = false
    for value in values where value.hasPrefix("list:") {
      let id = String(value.dropFirst("list:".count))
      if let list = w.catalog.activeGroup(id), list.parentID != nil {
        moved = w.moveList(list, to: nil) || moved
      }
    }
    return moved
  }
  private func listActions(for list: CollectionRecord, from target: ListRenameTarget) -> some View {
    let w = owner.activePane
    return ProjectActionMenu(
      w: w,
      group: list,
      onNewTask: { target in
        w.browse(group: target.id)
        w.openComposer()
      },
      onNewChildList: { target in
        newListParentID = target.id
        showNewListSheet = true
      },
      onRename: { _ in renameTarget = target },
      onAppearance: { appearanceList = $0 },
      onMove: { movingList = $0 },
      onDelete: requestDeleteList
    )
  }

  private func navigationItems(composerPresented: Bool) -> [SidebarItem] {
    let w = owner.activePane
    let tint = Kind.tasks.tint
    let newTitle = w.scope == .habits ? String(localized: "New habit") : String(localized: "New task")
    var items = [SidebarItem("compose", newTitle, icon: "plus", style: .compose,
      tint: tint, selected: composerPresented) { w.openComposer() }]
    items[0].tooltip = { .command(.newTask, titleOverride: newTitle) }
    for scope in [Scope.inbox, .today, .upcoming] {
      let active = w.scope == scope && w.group.isEmpty && w.namedView == nil && w.paneLayout != .projects
      let appearance = scope.navigationAppearance
      var item = SidebarItem("scope:" + scope.rawValue, scope.label, icon: appearance.symbol,
        style: .task, tint: tint, selected: active) { w.browse(scope) }
      item.iconTint = appearance.color
      item.tooltip = {
        switch scope {
        case .inbox: .init(title: String(localized: "Tasks without a list"))
        case .today: .init(title: String(localized: "Review today’s tasks and overdue work"))
        default: .init(title: String(localized: "Tasks scheduled after today"))
        }
      }
      item.canDrop = { values in
        !w.droppedTasks(from: values, includeTrashed: true).isEmpty
          || !w.droppedCalendarEvents(from: values).isEmpty
      }
      item.drop = { dropOnSidebarScope(scope, values: $0) }
      items.append(item)
    }
    do {
      let appearance = TaskNavigationAppearance.calendar
      var item = SidebarItem("calendar", String(localized: "Calendar"), icon: appearance.symbol,
        style: .task, tint: tint, selected: w.namedView == "calendar" && w.paneLayout == .calendar) {
        w.openCalendar()
      }
      item.tooltip = { .init(title: String(localized: "See tasks alongside calendar events")) }
      item.iconTint = appearance.color
      items.append(item)
    }
    do {
      let scope = Scope.all
      let active = w.scope == scope && w.group.isEmpty && w.namedView == nil && w.paneLayout != .projects
      let appearance = scope.navigationAppearance
      var item = SidebarItem("scope:" + scope.rawValue, scope.label, icon: appearance.symbol,
        style: .task, tint: tint, selected: active) { w.browse(scope) }
      item.iconTint = appearance.color
      item.tooltip = { .init(title: String(localized: "Browse tasks across all lists and the inbox")) }
      item.drop = { dropOnSidebarScope(scope, values: $0) }
      items.append(item)
    }
    do {
      let appearance = TaskNavigationAppearance.projects
      var item = SidebarItem("projects", String(localized: "Projects"), icon: appearance.symbol,
        style: .task, tint: tint, selected: w.paneLayout == .projects) { w.openPortfolio() }
      item.tooltip = { .init(title: String(localized: "Compare project progress and target dates")) }
      item.iconTint = appearance.color
      items.append(item)
    }
    do {
      let appearance = Scope.habits.navigationAppearance
      var item = SidebarItem("habits", Scope.habits.label, icon: appearance.symbol,
        style: .task, tint: tint, selected: w.scope == .habits) { w.browse(.habits) }
      item.tooltip = { .init(title: String(localized: "Check in and review habit streaks")) }
      item.iconTint = appearance.color
      items.append(item)
    }
    let add = {
      newListParentID = nil
      showNewListSheet = true
    }
    var lists = SidebarItem("lists", String(localized: "Lists"), style: .caption, tint: tint, height: 32)
    lists.add = .init(label: String(localized: "New list"), perform: add)
    lists.drop = dropOnListsRoot
    items.append(lists)
    let projects = w.catalog.activeProjects
    let roots = w.catalog.listChildren(of: nil, using: projects)
    if creatingProject {
      var field = SidebarItem("newProject", "", icon: "folder", style: .note, tint: tint)
      field.editor = .init(initial: "", placeholder: String(localized: "Project name")) { text in
        creatingProject = false
        guard let name = text?.trimmingCharacters(in: .whitespacesAndNewlines),
          !name.isEmpty, let created = w.createProject(named: name) else { return }
        w.browse(group: created.id)
      }
      items.append(field)
    } else if roots.isEmpty {
      items.append(SidebarItem("empty", String(localized: "New list…"), icon: "plus", style: .create,
        tint: tint, activate: add))
    }
    return items + sidebarListOutline(roots, projects: projects, depth: 0)
  }

  private func sidebarListOutline(
    _ lists: [CollectionRecord], projects: [String: CollectionRecord], depth: Int
  ) -> [SidebarItem] {
    let w = owner.activePane
    return lists.map { list in
      let children = w.catalog.listChildren(of: list.id, using: projects)
      let hasChildren = !children.isEmpty
      let expanded = w.expandedLists.contains(list.id)
      let descendants = sidebarListOutline(children, projects: projects, depth: depth + 1)
      var item = SidebarItem("project:" + list.id, list.name, icon: list.listIconName, style: .project,
        tint: Kind.tasks.tint, selected: w.group == list.id, depth: depth, children: descendants,
        expanded: expanded) { w.browse(group: list.id) }
      item.tooltip = { w.listPreview(list) }
      item.iconTint = list.listTintColor
      item.editIcon = { appearanceList = list }
      if hasChildren {
        item.toggle = { withAnimation(HaruMotion.taskChange(reduceMotion: reduceMotion)) { w.toggleListExpanded(list.id) } }
      }
      if renameTarget == .sidebar(list.id) {
        item.editor = .init(initial: list.name, placeholder: String(localized: "List name")) { value in
          if renameTarget == .sidebar(list.id) { renameTarget = nil }
          guard let value, value != list.name, let current = w.catalog.activeGroup(list.id) else { return }
          w.renameProject(current, to: value)
        }
      }
      item.actions { listActions(for: list, from: .sidebar(list.id)) }
      item.drag = .init(id: list.id) {
        AnyView(
          HStack(spacing: 7) {
            Image(systemName: list.listIconName)
              .font(.system(size: 12.5))
              .foregroundStyle(list.listTintColor)
            Text(list.name)
              .font(.system(size: 13, weight: .medium))
              .foregroundStyle(.primary)
              .lineLimit(1)
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 6)
          .background(Paper(), in: .rect(cornerRadius: DragDropTuning.previewCornerRadius))
          .overlay(
            RoundedRectangle(cornerRadius: DragDropTuning.previewCornerRadius)
              .stroke(HaruColors.primaryTone(opacity: 0.12), lineWidth: 0.75)
          )
          .shadow(color: HaruColors.blackOverlay(opacity: 0.14), radius: 8, y: 3)
        )
      }
      item.canDrop = { values in
        if let listID = values.first(where: { $0.hasPrefix("list:") }).map({ String($0.dropFirst(5)) }) {
          return listID != list.id && !w.catalog.listDescendantIDs(of: listID).contains(list.id)
        }
        return !w.droppedTasks(from: values, includeTrashed: true).isEmpty
          || !w.droppedCalendarEvents(from: values).isEmpty
      }
      item.drop = { values in
        let ok = dropOnSidebarProject(list, values: values)
        if DragSessionCoordinator.shared.localPayload == nil {
          DragSessionCoordinator.shared.endDrag(committed: ok)
        }
        return ok
      }
      item.targeted = { targeted in
        if targeted {
          if hasChildren && !expanded {
            DragSessionCoordinator.shared.springLoader.hover(
              id: "sidebar:\(list.id)",
              delay: DragDropTuning.sidebarSpringLoadDelay,
              expand: {
                guard !w.expandedLists.contains(list.id) else { return false }
                _ = withAnimation(HaruMotion.taskChange(reduceMotion: reduceMotion)) {
                  w.expandedLists.insert(list.id)
                }
                return true
              },
              revert: {
                _ = withAnimation(HaruMotion.taskChange(reduceMotion: reduceMotion)) {
                  w.expandedLists.remove(list.id)
                }
              }
            )
          }
        } else {
          DragSessionCoordinator.shared.springLoader.cancelHover(for: "sidebar:\(list.id)")
        }
      }
      return item
    }
  }

  private func trashDroppedTasks(_ values: [String]) -> Bool {
    let targets = w.droppedTasks(from: values)
    guard !targets.isEmpty else { return false }
    return w.changeFromDrop(targets, "trash")
  }
  private func completeDroppedTasks(_ values: [String]) -> Bool {
    let targets = w.droppedTasks(from: values).filter { $0.completed == nil && $0.canceled == nil }
    guard !targets.isEmpty else { return false }
    return w.changeFromDrop(targets, "complete")
  }
  private func dropOnSidebarScope(_ targetScope: Scope, values: [String]) -> Bool {
    let allDropped = w.droppedTasks(from: values, includeTrashed: true)
    let trashed = allDropped.filter(\.trashed)
    let closed = allDropped.filter { !$0.trashed && ($0.completed != nil || $0.canceled != nil) }
    var changed = false
    if !trashed.isEmpty {
      changed = w.restoreFromTrash(trashed, destination: targetScope == .inbox ? "" : nil) || changed
    }
    if !closed.isEmpty {
      w.bulkReopen(closed)
      changed = true
    }
    let tasks = allDropped.compactMap { w.item($0.id) }.filter { !$0.trashed }
    let events = w.droppedCalendarEvents(from: values)
    switch targetScope {
    case .inbox:
      if !tasks.isEmpty {
        var spec = TaskMoveSpec()
        spec.project = .clear
        return w.commitTaskDrop(tasks, spec: spec, actionLabel: "project", toastDestination: "Inbox") || changed
      }
      if !events.isEmpty {
        return w.createTasks(from: events, projectID: nil)
      }
    case .today:
      if !tasks.isEmpty {
        var spec = TaskMoveSpec()
        spec.schedule = .set(Date())
        return w.commitTaskDrop(tasks, spec: spec, actionLabel: "schedule", toastDestination: "Today") || changed
      }
      if !events.isEmpty {
        return w.createTasks(from: events, plannedOverride: Date())
      }
    case .upcoming:
      let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
      if !tasks.isEmpty {
        var spec = TaskMoveSpec()
        spec.schedule = .set(tomorrow)
        return w.commitTaskDrop(tasks, spec: spec, actionLabel: "schedule", toastDestination: "Tomorrow") || changed
      }
      if !events.isEmpty {
        return w.createTasks(from: events, plannedOverride: tomorrow)
      }
    case .all:
      if !events.isEmpty {
        return w.createTasks(from: events)
      }
    default:
      break
    }
    return changed
  }
  private func dropOnSidebarProject(_ project: CollectionRecord, values: [String]) -> Bool {
    var movedList = false
    for value in values where value.hasPrefix("list:") {
      let id = String(value.dropFirst("list:".count))
      if let dragged = w.catalog.activeGroup(id), w.catalog.canMoveList(dragged.id, to: project.id) {
        movedList = w.moveList(dragged, to: project.id) || movedList
      }
    }
    if movedList { return true }
    let allDropped = w.droppedTasks(from: values, includeTrashed: true)
    let trashed = allDropped.filter(\.trashed)
    let closed = allDropped.filter { !$0.trashed && ($0.completed != nil || $0.canceled != nil) }
    var changed = false
    if !trashed.isEmpty {
      changed = w.restoreFromTrash(trashed, destination: project.id) || changed
    }
    if !closed.isEmpty {
      w.bulkReopen(closed)
      changed = true
    }
    let tasks = allDropped.compactMap { w.item($0.id) }.filter { !$0.trashed }
    if !tasks.isEmpty {
      var spec = TaskMoveSpec()
      spec.project = .set(project.id)
      return w.commitTaskDrop(tasks, spec: spec, actionLabel: "project", toastDestination: project.name) || changed
    }
    let events = w.droppedCalendarEvents(from: values)
    if !events.isEmpty {
      return w.createTasks(from: events, projectID: project.id)
    }
    return changed
  }
}
private struct ProjectTitleLabel: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let project: CollectionRecord
  @SwiftUI.State private var hovering = false

  var body: some View {
    HStack(spacing: 4) {
      HaruTruncatedText(project.name, font: .system(size: 13, weight: .medium))
        .frame(minWidth: 24, alignment: .leading)
      Image(systemName: "chevron.down")
        .font(.system(size: 9.5, weight: .semibold))
        .foregroundStyle(.secondary)
    }
    .padding(.horizontal, 6)
    .frame(height: 26)
    .background(HaruColors.primaryTone(opacity: hovering ? 0.06 : 0), in: .rect(cornerRadius: 6))
    .contentShape(RoundedRectangle(cornerRadius: 6))
    .animation(HaruMotion.taskFeedback(reduceMotion: reduceMotion), value: hovering)
    .onHover { hovering = $0 }
  }
}

private struct PriorityGlyph: View {
  let level: Int?
  var body: some View {
    HStack(alignment: .bottom, spacing: 1.5) {
      ForEach(1...3, id: \.self) { bar in
        let active = (level ?? 0) >= bar
        RoundedRectangle(cornerRadius: 0.75)
          .fill(active ? activeColor : HaruColors.secondaryTone(opacity: level == nil ? 0.35 : 0.2))
          .frame(width: 2.5, height: CGFloat(3.0 + Double(bar) * 2.5))
      }
    }
    .frame(width: 13, height: 12, alignment: .bottom)
  }
  private var activeColor: Color {
    switch level {
    case 3: HaruColors.priorityHigh
    case 2: HaruColors.priorityMedium
    case 1: .secondary
    default: .secondary
    }
  }
}

private struct TaskSidebarOutline: View {
  @ObservedObject var composer: TaskComposerCoordinator
  let content: (Bool) -> SidebarOutline
  var body: some View { content(composer.isPresented) }
}



#if os(macOS)
final class TaskBreadcrumbTitleControl: NSControl {
  private(set) var titleText = ""
  private(set) var identifierText: String?
  var onClick: (() -> Void)?
  private var hovering = false
  private var trackingArea: NSTrackingArea?
  private var pendingIntrinsicInvalidation: DispatchWorkItem?
  private let identifierFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
  private let titleFont = NSFont.systemFont(ofSize: 13, weight: .medium)

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setAccessibilityRole(.button)
  }
  required init?(coder: NSCoder) { nil }

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  private func measured(_ text: String, font: NSFont) -> CGFloat {
    ceil((text as NSString).size(withAttributes: [.font: font]).width)
  }
  private var identifierWidth: CGFloat {
    guard let identifierText, !identifierText.isEmpty else { return 0 }
    return measured(identifierText, font: identifierFont)
  }
  private var titleNaturalWidth: CGFloat {
    guard !titleText.isEmpty else { return 0 }
    return measured(titleText, font: titleFont)
  }
  override var intrinsicContentSize: NSSize {
    let idWidth = identifierWidth
    return NSSize(width: idWidth + (idWidth > 0 ? 7 : 0) + titleNaturalWidth + 12, height: 26)
  }

  func configure(title: String, identifier: String?) {
    guard title != titleText || identifier != identifierText else { return }
    titleText = title
    identifierText = identifier
    let label = [identifier, title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    setAccessibilityLabel(label)
    needsDisplay = true
    guard pendingIntrinsicInvalidation == nil else { return }
    // Keep the commit callback inside the frame budget; the header resizes on
    // the next tick without invalidating the surrounding SwiftUI detail tree.
    let work = DispatchWorkItem { [weak self] in
      self?.pendingIntrinsicInvalidation = nil
      self?.invalidateIntrinsicContentSize()
    }
    pendingIntrinsicInvalidation = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.012, execute: work)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea { removeTrackingArea(trackingArea) }
    let area = NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    trackingArea = area
  }
  override func mouseEntered(with event: NSEvent) {
    hovering = true
    needsDisplay = true
  }
  override func mouseExited(with event: NSEvent) {
    hovering = false
    needsDisplay = true
  }
  override func mouseDown(with event: NSEvent) {
    onClick?()
  }

  override func draw(_ dirtyRect: NSRect) {
    if hovering {
      NSColor.labelColor.withAlphaComponent(0.06).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
    let content = bounds.insetBy(dx: 6, dy: 0)
    guard content.width > 0 else { return }
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    paragraph.alignment = .left
    var x = content.minX
    let idWidth = identifierWidth
    if let identifierText, !identifierText.isEmpty, idWidth > 0 {
      let width = min(idWidth, content.width)
      let rect = CGRect(x: x, y: (bounds.height - 16) / 2, width: width, height: 16)
      (identifierText as NSString).draw(
        with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
        attributes: [.font: identifierFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph],
        context: nil)
      x += idWidth + 7
    }
    let remaining = content.maxX - x
    guard remaining > 1, !titleText.isEmpty else { return }
    let rect = CGRect(x: x, y: (bounds.height - 17) / 2, width: remaining, height: 17)
    (titleText as NSString).draw(
      with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
      attributes: [.font: titleFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph],
      context: nil)
  }
}

struct TaskLiveBreadcrumbTitleButton: NSViewRepresentable {
  let w: AppModel
  let row: Row
  let action: () -> Void

  @MainActor final class Coordinator {
    var w: AppModel
    var rowID: UUID
    var action: () -> Void
    weak var view: TaskBreadcrumbTitleControl?
    private var cancellable: AnyCancellable?

    init(w: AppModel, rowID: UUID, action: @escaping () -> Void) {
      self.w = w
      self.rowID = rowID
      self.action = action
    }

    func subscribe() {
      cancellable = w.titleUpdates.sink { [weak self] id in
        MainActor.assumeIsolated {
          guard let self, id == self.rowID else { return }
          self.applyCurrentTitle()
        }
      }
    }

    func applyCurrentTitle() {
      guard let current = w.item(rowID) else { return }
      view?.configure(title: current.name, identifier: w.catalog.identifier(for: current))
    }
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(w: w, rowID: row.id, action: action)
  }

  func makeNSView(context: Context) -> TaskBreadcrumbTitleControl {
    let control = TaskBreadcrumbTitleControl(frame: .zero)
    control.onClick = { [weak coordinator = context.coordinator] in coordinator?.action() }
    context.coordinator.view = control
    context.coordinator.subscribe()
    context.coordinator.applyCurrentTitle()
    return control
  }

  func updateNSView(_ nsView: TaskBreadcrumbTitleControl, context: Context) {
    if context.coordinator.w !== w || context.coordinator.rowID != row.id {
      context.coordinator.w = w
      context.coordinator.rowID = row.id
      context.coordinator.subscribe()
    }
    context.coordinator.action = action
    context.coordinator.applyCurrentTitle()
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: TaskBreadcrumbTitleControl, context: Context) -> CGSize? {
    let natural = nsView.intrinsicContentSize
    let width = proposal.width.map { min(max(0, $0), natural.width) } ?? natural.width
    return CGSize(width: width, height: 26)
  }
}
#else
private struct TaskLiveBreadcrumbTitleButton: View {
  @ObservedObject var w: AppModel
  let row: Row
  let action: () -> Void
  @SwiftUI.State private var title: String
  @SwiftUI.State private var identifier: String?

  init(w: AppModel, row: Row, action: @escaping () -> Void) {
    self.w = w
    self.row = row
    self.action = action
    _title = State(initialValue: row.name)
    _identifier = State(initialValue: w.catalog.identifier(for: row))
  }

  var body: some View {
    TaskBreadcrumbTitleButton(title: title, identifier: identifier, action: action)
      .onReceive(w.titleUpdates) { id in
        guard id == row.id, let current = w.item(row.id) else { return }
        title = current.name
        identifier = w.catalog.identifier(for: current)
      }
      .onChange(of: row) { _, current in
        if title != current.name { title = current.name }
        let nextIdentifier = w.catalog.identifier(for: current)
        if identifier != nextIdentifier { identifier = nextIdentifier }
      }
  }
}
#endif

struct TaskDetailView<HeaderUtilities: View>: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ObservedObject var w: AppModel
  let row: Row
  let headerPadding: CGFloat
  let paneWidth: CGFloat
  let contentInset: CGFloat
  @ViewBuilder let headerUtilities: () -> HeaderUtilities
  @SwiftUI.State private var titleEditing = TaskTitleEditingState()
  @SwiftUI.State private var titleFocusRequest = 0
  @SwiftUI.State private var titleDraft = TaskTitleDraft()
  @SwiftUI.State private var exportingMarkdown = false
  @SwiftUI.State private var markdownDocument: MarkdownBundle?
  @SwiftUI.State private var exportingPDF = false
  @SwiftUI.State private var pdfDocument: PrintDocument?
  @SwiftUI.State private var showingVersionHistory = false
  @StateObject private var findSession = DocumentFindSession()
  @StateObject private var titleCompletion = TaskCompletionController()
  private func close() {
    w.highlighted = nil
    w.selected = nil
  }

  private var titleEditingBinding: Binding<Bool> {
    Binding(
      get: { titleEditing.isEditing },
      set: { titleEditing.isEditing = $0 })
  }

  var body: some View {
    let isCompleted = row.completed != nil

    VStack(spacing: 0) {
      // Edge-anchored window chrome only — no toolbar background or divider.
      WindowChrome.EdgeRow(
        leadingCollapsed: false,
        center: {
          TaskBreadcrumb(w: w, ancestors: Array(w.ownership(of: row).dropLast())) {
            TaskLiveBreadcrumbTitleButton(w: w, row: row) {
              titleEditing.isEditing = true
              titleFocusRequest += 1
            }
            .haruTooltip("Edit task title")
            .contextMenu {
              HaruButton("Edit task title", systemImage: "pencil") {
                titleEditing.isEditing = true
                titleFocusRequest += 1
              }
              TaskIdentifierActions(w: w, row: row)
              HaruButton("Copy link", systemImage: "link") {
                w.copyLinks([row])
              }
            }
          }
        },
        trailing: {
            HStack(spacing: 2) {
              let rows = w.visible
              if rows.count > 1, let index = rows.firstIndex(where: { $0.id == row.id }) {
                ChromeIconButton(
                  systemImage: "chevron.up",
                  label: "Previous task",
                  shortcut: .init(parsing: "⌥⌘↑"),
                  disabled: index <= 0,
                  fontSize: 11.5,
                  weight: .semibold
                ) {
                  w.navigate(-1)
                }

                ChromeIconButton(
                  systemImage: "chevron.down",
                  label: "Next task",
                  shortcut: .init(parsing: "⌥⌘↓"),
                  disabled: index >= rows.count - 1,
                  fontSize: 11.5,
                  weight: .semibold
                ) {
                  w.navigate(1)
                }
              }

              if !row.trashed && row.pinned {
                ChromeIconButton(
                  systemImage: "pin.fill",
                  label: "Pinned — click to unpin",
                  helpText: String(localized: "Unpin"),
                  shortcut: .init(parsing: "⌥F"),
                  active: true,
                  tint: Kind.journal.tint,
                  fontSize: 12
                ) {
                  w.binding(row, \.pinned).wrappedValue = false
                }
              }

              if !row.trashed {
                HaruActionPopover {
                  HaruButton(
                    row.pinned ? "Unpin" : "Pin",
                    systemImage: row.pinned ? "pin.slash" : "pin"
                  ) {
                    w.binding(row, \.pinned).wrappedValue.toggle()
                  }
                  HaruButton("Copy link", systemImage: "link") {
                    w.copyLinks([row])
                  }
                  TaskIdentifierActions(w: w, row: row)
                  HaruButton("View connections", systemImage: "arrow.triangle.branch") {
                    w.showGraph(row.id)
                  }
                  .disabled(row.revision == 0)
                  HaruActionGroup("Relationships", systemImage: "link") {
                    HaruButton("Blocked by…", systemImage: "hand.raised") { w.present(.require, [row]) }
                    HaruButton("Blocks…", systemImage: "exclamationmark.octagon") { w.present(.blocks, [row]) }
                    HaruButton("Related to…", systemImage: "link") { w.present(.related, [row]) }
                    HaruButton("Parent task…", systemImage: "arrow.up.to.line") { w.present(.parent, [row]) }
                  }
                  HaruButton("Duplicate", systemImage: "plus.square.on.square") {
                    w.duplicate(row)
                  }
                  Divider()
                  HaruButton("Move to…", systemImage: "folder") {
                    w.present(.move, [row])
                  }
                  if row.canceled == nil && row.completed == nil {
                    HaruActionGroup("Convert to", systemImage: "arrow.triangle.swap") {
                      HaruButton("Convert checklist to subtasks…", systemImage: "list.bullet.indent") {
                        w.present(.checklist, [row])
                      }
                      HaruButton("Convert to project…", systemImage: "folder.badge.plus") {
                        w.present(.promote, [row])
                      }
                      HaruButton("Merge into another task…", systemImage: "arrow.triangle.merge") {
                        w.present(.merge, [row])
                      }
                    }
                  }
                  HaruButton("Save as template", systemImage: "doc.on.doc") {
                    w.template(row.id.uuidString, revision: row.revision, saving: true)
                  }
                  HaruButton("Version history", systemImage: "clock.arrow.circlepath") {
                    showingVersionHistory = true
                  }
                  HaruActionGroup("Export", systemImage: "square.and.arrow.up") {
                    HaruButton("Export Markdown…", systemImage: "doc.text") {
                      do {
                        markdownDocument = try w.markdown([row])
                        exportingMarkdown = true
                      } catch { w.error = error.localizedDescription }
                    }
                    HaruButton("Export PDF…", systemImage: "doc.richtext") {
                      do {
                        pdfDocument = try PrintDocument(PrintDocument.pages(for: [row]))
                        exportingPDF = true
                      } catch { w.error = error.localizedDescription }
                    }
                  }
                  Divider()
                  if row.canceled != nil {
                    HaruButton("Reopen", systemImage: "arrow.uturn.backward") {
                      w.change([row], "restore")
                    }
                  } else if row.completed == nil {
                    HaruButton("Cancel task", systemImage: "xmark.circle") {
                      w.change([row], "cancel")
                    }
                  }
                  if row.recurrence != nil && row.completed == nil && row.canceled == nil {
                    HaruButton("Track as habit", systemImage: "repeat.circle") { w.trackHabit(row) }
                  }
                  HaruButton("Move to Trash", systemImage: "trash", role: .destructive) { w.trash(row) }
                } label: {
                  Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .fixedSize()
                .haruTooltip(String(localized: "More actions"))
                .accessibilityLabel("More task actions")
              }
              headerUtilities()
            }
        }
      )
      .padding(.leading, headerPadding)

      // Measure from the fixed trailing edge. Both sidebar toggles can change
      // the document's leading edge without changing the window width.
      let margin = max(0, paneWidth - contentInset - HaruMetrics.documentWidth - 80) / 2
      TaskViewport(documentOrigin: margin - paneWidth) {
        let sectionSpacing = HaruMetrics.sectionGap
        VStack(alignment: .leading, spacing: sectionSpacing) {
          if row.trashed {
            HStack(spacing: 10) {
              Image(systemName: "trash").foregroundStyle(.secondary)
              Text("This task is in Trash.").foregroundStyle(.secondary)
              Spacer()
              HaruButton("Restore") { w.trash(row) }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .font(.callout)
            .padding(12)
            .background(Paper(sidebar: true), in: .rect(cornerRadius: 10))
            .overlay(
              RoundedRectangle(cornerRadius: 10).stroke(HaruColors.primaryTone(opacity: 0.08), lineWidth: 1))
          }
          DocumentRecoveryNotice(library: w, id: row.id)

          let readOnly = row.trashed || w.isReadOnly(row.id)
          // Title & completion control
          let titleFontSize = HaruMetrics.documentTitle
          let capHalf = NSFont.systemFont(ofSize: titleFontSize, weight: .semibold).capHeight / 2
          HStack(alignment: .firstTextBaseline, spacing: 12) {
            if !row.trashed {
              TaskStateControl(w: w, row: row, size: 21, hitTarget: 24)
                .disabled(readOnly)
                .alignmentGuide(.firstTextBaseline) { d in
                  d[VerticalAlignment.center] + capHalf
                }
            }

            VStack(alignment: .leading, spacing: sectionSpacing) {
              VStack(alignment: .leading, spacing: 6) {
                TaskTitleField(text: titleDraft.binding(for: row, in: w), editing: titleEditingBinding,
                  size: titleFontSize, completed: isCompleted || row.canceled != nil,
                  completion: titleCompletion, focusRequest: titleFocusRequest,
                  onEditingEnded: { titleDraft.flush(for: row.id, in: w) })
                  .disabled(readOnly)
                  .onAppear {
                    w.prepareTitleEditing()
                    TaskSearchWarmup.start()
                    titleCompletion.configure(library: w, excludingTaskID: row.id, enableDuplicates: false) { action in
                      Todo.prepareCompletionAction(action, to: row.id, in: w)
                    }
                    titleCompletion.prepare()
                  }
                  .onChange(of: row.id) { _, newID in
                    titleCompletion.configure(library: w, excludingTaskID: newID, enableDuplicates: false) { action in
                      Todo.prepareCompletionAction(action, to: newID, in: w)
                    }
                  }
                if row.canceled != nil && !row.trashed {
                  HStack(spacing: 8) {
                    Text("Canceled").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    HaruButton("Restore") { w.change([row], "restore") }
                      .buttonStyle(.bordered).controlSize(.mini)
                  }
                }
              }

              // Description & inline attachments
              TaskDetails(
                w: w, row: row, text: w.binding(row, \.body), query: w.query,
                findSession: findSession
              )
              .textFieldStyle(.plain)
              .disabled(readOnly)

              TaskSubtasksSection(w: w, row: row) { target in
                w.highlighted = nil
                w.selected = target.id
              }
              .disabled(readOnly)

              TaskActivitySection(w: w, row: row)
            }
          }
        }
        .frame(maxWidth: HaruMetrics.documentWidth, alignment: .leading)
        .padding(.horizontal, 40)
        .padding(.top, 20)
        .padding(.bottom, 64)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.trailing, contentInset)
      }
      .overlay(alignment: .topTrailing) {
        if findSession.isPresented {
          HaruDocumentFindBar(session: findSession, tint: Kind.tasks.tint)
            .padding(.top, 8)
            .padding(.trailing, 16 + contentInset)
            .transition(.opacity)
        }
      }
    }
    .fileExporter(
      isPresented: $exportingMarkdown, document: markdownDocument, contentType: .folder,
      defaultFilename: row.name
    ) { result in
      markdownDocument = nil
      if case .failure(let error) = result { w.error = error.localizedDescription }
    }
    .sheet(isPresented: $showingVersionHistory) {
      VersionHistory(library: w, row: row).haruTooltipHost()
    }
    .fileExporter(
      isPresented: $exportingPDF, document: pdfDocument, contentType: .pdf,
      defaultFilename: row.name
    ) { result in
      pdfDocument = nil
      if case .failure(let error) = result { w.error = error.localizedDescription }
    }
    .background(
      TaskWindowKeyMonitor(
        canClose: {
          w.ownsKeyboard && !titleEditing.isEditing
            && !exportingMarkdown
            && !exportingPDF
            && w.scheduleID == nil
            && w.panel == nil && w.connection == nil
            && !w.composer.isPresented
            && !w.inlineSubtaskComposer.isPresented
            && w.paletteMode == nil
            && w.review == nil
            && w.repeatTask == nil
            && w.repeatProject == nil
            && !w.searchActive
        },
        onEscape: {
          if w.dismissCompletionToast() { return }
          if w.pendingChord != nil {
            w.pendingChord = nil
          } else {
            close()
          }
        }
      )
    )
    .onKeyPress(phases: [.down]) { key in
      guard !titleEditing.isEditing, !(NSApp.keyWindow?.firstResponder is NSTextView) else { return .ignored }
      if key.key == .escape { return .ignored }
      let flags = NSEvent.ModifierFlags(rawValue: UInt(key.modifiers.rawValue))
      return w.handleTaskKey(key.key.character, key.characters, flags) ? .handled : .ignored
    }
    .onDisappear {
      let hadDraft = titleDraft.hasPendingDraft
      titleDraft.flush(for: row.id, in: w)
      if hadDraft { w.objectWillChange.send() }
      if w.inlineSubtaskComposer.isActive(for: row.id, surface: .detail) {
        w.inlineSubtaskComposer.dismiss()
      }
    }
  }
}

private struct TaskWindowKeyMonitor: NSViewRepresentable {
  typealias Handler = (NSEvent, NSEvent.ModifierFlags) -> Bool
  let handle: Handler

  init(handle: @escaping Handler) { self.handle = handle }

  init(canClose: @escaping () -> Bool, onEscape: @escaping () -> Void) {
    handle = { event, modifiers in
      guard event.keyCode == 53, modifiers.isEmpty, canClose() else { return false }
      onEscape()
      return true
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator(handle) }

  func makeNSView(context: Context) -> HostView {
    let view = HostView()
    view.onWindowChange = { [weak coordinator = context.coordinator] window in
      coordinator?.attach(to: window)
    }
    return view
  }

  func updateNSView(_ nsView: HostView, context: Context) {
    context.coordinator.handle = handle
    context.coordinator.attach(to: nsView.window)
  }

  static func dismantleNSView(_ nsView: HostView, coordinator: Coordinator) {
    nsView.onWindowChange = nil
    coordinator.teardown()
  }

  final class HostView: NSView {
    var onWindowChange: ((NSWindow?) -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      onWindowChange?(window)
    }
  }

  final class Coordinator {
    var handle: Handler
    private weak var window: NSWindow?
    private var keyMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var openMenus: Set<ObjectIdentifier> = []
    private var openPopovers: Set<ObjectIdentifier> = []
    private var lastTransientDismissUptime: TimeInterval = 0
    private var lastTransientDismissEventTimestamp: TimeInterval?

    init(_ handle: @escaping Handler) { self.handle = handle }

    deinit {
      teardown()
    }

    func attach(to newWindow: NSWindow?) {
      window = newWindow
      guard newWindow != nil else {
        teardown()
        return
      }
      installIfNeeded()
    }

    private func installIfNeeded() {
      if observers.isEmpty {
        let nc = NotificationCenter.default
        observers.append(
          nc.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
          ) { [weak self] note in
            if let obj = note.object as AnyObject? {
              self?.openMenus.insert(ObjectIdentifier(obj))
            }
          }
        )
        observers.append(
          nc.addObserver(
            forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main
          ) { [weak self] note in
            guard let self else { return }
            if let obj = note.object as AnyObject? {
              self.openMenus.remove(ObjectIdentifier(obj))
            }
            self.lastTransientDismissUptime = ProcessInfo.processInfo.systemUptime
            self.lastTransientDismissEventTimestamp = NSApp.currentEvent?.timestamp
          }
        )
        observers.append(
          nc.addObserver(
            forName: NSPopover.willShowNotification, object: nil, queue: .main
          ) { [weak self] note in
            if let obj = note.object as AnyObject? {
              self?.openPopovers.insert(ObjectIdentifier(obj))
            }
          }
        )
        observers.append(
          nc.addObserver(
            forName: NSPopover.didCloseNotification, object: nil, queue: .main
          ) { [weak self] note in
            guard let self else { return }
            if let obj = note.object as AnyObject? {
              self.openPopovers.remove(ObjectIdentifier(obj))
            }
            self.lastTransientDismissUptime = ProcessInfo.processInfo.systemUptime
            self.lastTransientDismissEventTimestamp = NSApp.currentEvent?.timestamp
          }
        )
      }

      if keyMonitor == nil {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
          guard let self else { return event }
          return self.handleKeyDown(event)
        }
      }
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
      guard !event.isARepeat else { return event }
      let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        .subtracting([.capsLock, .numericPad, .function])

      guard let window, window.isKeyWindow, event.window === window else { return event }
      guard window.attachedSheet == nil, NSApp.modalWindow == nil else { return event }
      guard RunLoop.current.currentMode != .eventTracking else { return event }
      guard openMenus.isEmpty, openPopovers.isEmpty else { return event }

      if let dismissedTS = lastTransientDismissEventTimestamp, dismissedTS == event.timestamp {
        return event
      }
      if ProcessInfo.processInfo.systemUptime - lastTransientDismissUptime < 0.08 {
        return event
      }

      guard !(window.firstResponder is NSTextView) else { return event }
      return handle(event, modifiers) ? nil : event
    }

    func teardown() {
      if let keyMonitor {
        NSEvent.removeMonitor(keyMonitor)
        self.keyMonitor = nil
      }
      for observer in observers {
        NotificationCenter.default.removeObserver(observer)
      }
      observers.removeAll()
      openMenus.removeAll()
      openPopovers.removeAll()
    }
  }
}

private extension View {
  func taskWorkingSurface(inset: Bool) -> some View {
    clipShape(.rect(cornerRadius: inset ? HaruMetrics.surfaceRadius : 0))
      .padding(.bottom, inset ? HaruMetrics.surfaceInset : 0)
  }
}
