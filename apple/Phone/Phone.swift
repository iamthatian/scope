import CloudKit
import SwiftUI
import UIKit

@MainActor final class PhoneSession: NSObject, UIApplicationDelegate, ObservableObject {
  let library = AppModel()
  @Published var busy = false
  @Published var problem: String?
  @Published var lastSync: Date?
  private var token: Int32 = 0
  private var dirty: Task<Void, Never>?
  private lazy var cloud = CloudSync(domain: library.kind) { [weak self] message in
    guard let self else { return }
    if let message {
      problem = message
    } else {
      #if TASKS
        library.refreshFromSync()
      #else
        library.reload()
        library.refresh()
      #endif
    }
  }
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    #if DEBUG && TASKS
      if let raw = ProcessInfo.processInfo.environment["HARU_CALENDAR_PROBE"],
        let nonce = UUID(uuidString: raw)
      {
        try? Data(InputPlan.calendarProbe().utf8).write(
          to: URL.cachesDirectory.appending(path: nonce.uuidString + ".txt"), options: .atomic)
        return true
      }
    #endif
    #if DEBUG && HARU_APP_GROUPS
      if Live.active { return true }
    #endif
    guard Storage.benchmarkRoot == nil else { return true }
    #if DEBUG && !targetEnvironment(simulator)
      // Report local storage independently of network or account availability.
      if let raw = ProcessInfo.processInfo.environment["HARU_INSTALL_PROBE"],
        let probe = UUID(uuidString: raw)
      {
        let report: String
        do {
          let request = try Storage.Request(library.kind, .libraryStatus)
          let stats = try Storage.perform(request, as: String.self).dataStatus ?? "status=missing"
          report = "\(stats) ready=\(library.ready ? 1 : 0)"
        } catch {
          report = "status=failed code=\((error as NSError).code)"
        }
        try? Data("\(report) probe=\(probe.uuidString)".utf8).write(
          to: URL.cachesDirectory.appending(path: "haru-install-status.txt"), options: .atomic)
      }
    #endif
    #if TASKS
      UNUserNotificationCenter.current().delegate = self
    #endif
    #if !targetEnvironment(simulator)
      application.registerForRemoteNotifications()
      notify_register_dispatch(library.kind.scheme + ".changed", &token, .main) { [weak self] _ in
        Task { @MainActor in self?.changed() }
      }
    #endif
    return true
  }
  func changed() {
    guard Storage.benchmarkRoot == nil else { return }
    #if !targetEnvironment(simulator)
      dirty?.cancel()
      dirty = Task {
        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        await cloud.wake()
      }
    #endif
  }
  func sync() async {
    guard Storage.benchmarkRoot == nil, library.ready, !busy else { return }
    library.reload()
    library.refresh()
    #if !targetEnvironment(simulator)
      busy = true
      defer { busy = false }
      if await cloud.syncNow() {
        problem = nil
        lastSync = Date()
        #if DEBUG
          if let request = try? Storage.Request(library.kind, .libraryStatus),
            let stats = try? Storage.perform(request, as: String.self).dataStatus
          {
            try? Data(stats.utf8).write(
              to: URL.cachesDirectory.appending(path: "haru-sync-status.txt"), options: .atomic)
          }
        #endif
      }
    #endif
  }
}

@main struct HaruPhone: App {
  @AppStorage("HaruAppearance") private var appearance = "system"
  @UIApplicationDelegateAdaptor(PhoneSession.self) var session
  @Environment(\.scenePhase) private var phase
  var body: some Scene {
    WindowGroup {
      #if DEBUG
        if Storage.benchmarkRoot != nil {
          DeviceBenchmark()
        } else {
          #if HARU_APP_GROUPS
            if Live.active {
              PhoneCloudCheck()
            } else {
              home
            }
          #else
            home
          #endif
        }
      #else
        home
      #endif
    }
  }
  private var home: some View {
    PrivacyGate { PhoneHome(w: session.library, session: session) }
      .tint(session.library.kind.tint).haruTheme(appearance)
      .haruTooltipHost()
      .task { await session.sync() }
      .onChange(of: phase) {
        if phase == .active { Task { await session.sync() } }
        if phase == .background {
          session.library.retry()
          session.changed()
        }
      }
  }
}

#if DEBUG && HARU_APP_GROUPS
  private struct PhoneCloudCheck: View {
    private typealias ProbeState<Value> = SwiftUI.State<Value>
    @ProbeState private var status = "Checking encrypted iCloud sync…"
    @ProbeState private var started = false
    var body: some View {
      Text(status).padding().task {
        guard !started else { return }
        started = true
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }
        status = await Live.phone()
      }
    }
  }
#endif

struct PhoneNavigation: View {
  @ObservedObject var w: AppModel
  let open: (UUID) -> Void
  func step(_ delta: Int) {
    w.step(delta, in: w.visible)
    if let id = w.selected { open(id) }
  }
  var body: some View {
    HaruButton("Back", systemImage: "chevron.backward") { w.travel(back: true, in: w.visible) }
      .keyboardShortcut("[").disabled(!w.canGoBack)
    HaruButton("Forward", systemImage: "chevron.forward") { w.travel(back: false, in: w.visible) }
      .keyboardShortcut("]").disabled(!w.canGoForward)
    HaruButton("Previous item") { step(-1) }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
    HaruButton("Next item") { step(1) }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
    ChangeCommands(library: w)
  }
}

struct PhoneHome: View {
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var typeSize
  @ObservedObject var w: AppModel
  @ObservedObject var session: PhoneSession
  @ViewState private var path = [UUID]()
  #if JOURNAL
    @ViewState private var calendarPath = [UUID]()
    @ViewState private var mediaPath = [UUID]()
    @ViewState private var mapsPath = [UUID]()
  #endif
  @ViewState private var showingFilters = false
  @ViewState private var headingVisible = false
  private enum Destination: Hashable {
    case collection, directory, upcoming, calendar, media, maps, shortcut
  }
  @ViewState private var tab = Destination.collection
  #if TASKS
    @ViewState private var habitAnchor = Date()
    @ViewState private var previousScope = Scope.today
    @ViewState private var previousProject = ""
    @ViewState private var previousFilter = SearchFilter()
    @ViewState private var previousNamedView: String?
  #endif
  @AppStorage("FavoriteDestination") private var favorite = ""
  @ViewState private var extending = false
  @ViewState private var resumed = false
  @ViewState private var searchedFromDay = false
  #if NOTES
    @ViewState private var creatingFolder = false
    @ViewState private var newFolderName = ""
    @ViewState private var renamingFolderID: String?
    @ViewState private var renameFolderText = ""
    @ViewState private var deletingFolder: CollectionRecord?
    @FocusState private var newFolderFocused: Bool
    @FocusState private var renameFolderFocused: Bool
  #endif
  #if TASKS
    @StateObject private var calendar = AppleCalendar()
    @ViewState private var creatingProject = false
    @ViewState private var newProjectName = ""
    @ViewState private var showNewListSheet = false
    @ViewState private var newListParentID: String?
    @ViewState private var appearanceList: CollectionRecord?
    @ViewState private var movingList: CollectionRecord?
    @ViewState private var deletingParentList: CollectionRecord?
    @ViewState private var renameTarget: ListRenameTarget?
    @FocusState private var newProjectFocused: Bool
  #endif
  private var showsInlineHeading: Bool {
    #if TASKS
      if w.layout == .board || w.layout == .matrix { return false }
    #endif
    return headingVisible && !w.selecting && w.query.isEmpty
  }

  private var showHeading: Bool {
    #if TASKS
      if let list = w.currentProject, renameTarget == .title(list.id) { return false }
    #endif
    return w.query.isEmpty
  }

  private var itemList: some View {
    typealias Item = PhoneListViewport.Item
    var top: [Item] = []
    var rows: [Item] = []
    var tail: [Item] = []
    var gallery = false
    if showHeading {
      top.append(Item(.heading) {
        CompactHeading(w: w, title: title)
          .onAppear { headingVisible = true }
          .onDisappear { headingVisible = false }
      })
    }
    #if !TASKS
      if w.filter.advanced || w.tagFilter != nil || w.filter.rule != nil || w.filter.grouping != nil
        || w.filter.sort != nil
      {
        top.append(Item(.filters) { ActiveFilters(w: w) })
      }
    #endif
    #if TASKS
      if let list = w.currentProject, renameTarget == .title(list.id) {
        top.append(Item(.titleEditor) {
          ListRenameField(w: w, list: list, target: .title(list.id), selection: $renameTarget)
            .font(.largeTitle.bold())
        })
      }
      if w.currentProject != nil && w.scope != .trash && !w.isHistory {
        top.append(Item(.controls) {
          HStack(spacing: 8) {
            Spacer()
            if let project = w.currentProject {
              ProjectEllipsisButton(
                w: w,
                group: project,
                onNewTask: { target in
                  w.browse(.all, group: target.id)
                  w.openComposer()
                },
                onNewChildList: { target in
                  newListParentID = target.id
                  showNewListSheet = true
                },
                onRename: { renameTarget = .title($0.id) },
                onAppearance: { appearanceList = $0 },
                onMove: { movingList = $0 },
                onDelete: { target in
                  if !w.catalog.listChildren(of: target.id).isEmpty {
                    deletingParentList = target
                  } else {
                    _ = w.deleteProject(target)
                  }
                }
              )
            }
          }
        })
      }
    #endif
    #if TASKS
      let habits = w.listHabitRows
      let noHabits = habits.isEmpty
    #else
      let noHabits = true
    #endif
    if noHabits && w.visible.isEmpty && !w.hasMoreSearch && !w.searchLoading {
      top.append(Item(.empty) {
        ContentUnavailableView {
          Label(emptyTitle, systemImage: symbol)
        } description: {
          #if TASKS
            if w.hasActiveFilter { Text("No tasks match the current filters.") }
          #else
            EmptyView()
          #endif
        } actions: {
          if canClearFilters {
            HaruButton("Clear filters") { w.clearViewFilters() }
          } else if w.scope == .trash {
            HaruButton(verbatim: "Back to " + (w.kind == .journal ? "entries" : w.kind.rawValue.lowercased())) {
              w.browse()
            }
          }
        }
      })
    }
    #if TASKS
      let grouped = w.listSections(with: habits)
      // Distinct groups can have the same displayed title (e.g. a real
      // “No label” tag alongside the untagged group).
      var occurrences = [String: Int]()
      for section in grouped.sections {
        let index = occurrences[section.id, default: 0]
        occurrences[section.id] = index + 1
        let key = "\(index):\(section.id)"
        if section.label != nil || section.day != nil {
          rows.append(Item(.header(key), group: .section(section)))
        }
        if !w.isSectionFolded(section) {
          for row in section.rows { rows.append(Item(.record(key, row.id))) }
          for habit in section.habits {
            rows.append(Item(.habit(key, habit.id), group: .habit(habit)))
          }
        }
      }
      if !grouped.remainder.isEmpty {
        rows.append(Item(.remainder, group: .habits(grouped.remainder)))
        if !w.habitsCollapsed {
          for habit in grouped.remainder {
            rows.append(Item(.habit(nil, habit.id), group: .habit(habit)))
          }
        }
      }
    #else
      #if NOTES
        gallery = w.gallery
        rows = w.visible.map { Item(.record("", $0.id)) }
      #elseif JOURNAL
        if w.history && w.query.isEmpty && w.scope != .trash {
          for month in w.timelineMonths {
            rows.append(Item(.month(month.key, month.title)))
            for entry in month.entries { rows.append(Item(.record("", entry.id))) }
          }
        } else {
          rows = w.visible.map { Item(.record("", $0.id)) }
        }
      #endif
    #endif
    if w.hasMoreSearch || w.searchLoading {
      tail.append(Item(.continuation))
    }
    return PhoneListViewport(library: w, gallery: gallery, top: top, rows: rows, tail: tail,
      refresh: { await session.sync() },
      open: { id in
        if !w.selecting { path = [id] }
        else if extending {
          w.selectRange(to: id, in: w.visible)
          extending = false
        } else { w.toggleSelection(id, in: w.visible) }
      },
      menu: { row, presented in
        AnyView(HaruActionList(close: { presented.wrappedValue = false }) { rowActions(row) })
      })
    .ignoresSafeArea(.container, edges: .vertical)
  }

  @ViewBuilder private func rowActions(_ row: Row) -> some View {
    let isSelected = w.selection.contains(row.id)
    if w.selecting {
      HaruButton("Select through here", systemImage: "arrow.up.and.down") {
        w.selectRange(to: row.id, in: w.visible)
      }
      HaruButton(isSelected ? "Deselect" : "Select", systemImage: "checkmark.square") {
        w.toggleSelection(row.id, in: w.visible)
      }
    } else if !row.trashed {
      #if TASKS
        HaruButton(
          row.completed != nil || row.canceled != nil ? "Reopen" : "Complete",
          systemImage: row.completed != nil || row.canceled != nil
            ? "arrow.uturn.backward.circle" : "checkmark.circle"
        ) { w.toggle(row) }
        HaruActionGroup("Change status", systemImage: "circle.dashed") {
          ForEach(w.availableStages(for: row)) { option in
            HaruButton(verbatim: option.name) { w.change([row], "stage", .stage(option)) }
          }
        }
        Divider()
      #endif
      HaruButton("Select", systemImage: "checkmark.square") {
        w.toggleSelection(row.id, in: w.visible)
      }
      Divider()
      HaruButton("Move to Trash", systemImage: "trash", role: .destructive) { w.trash(row) }
    }
  }

  @ToolbarContentBuilder private var libraryToolbar: some ToolbarContent {
    ToolbarItemGroup(placement: .topBarLeading) {

      #if TASKS
        if !w.showingOverview && !w.isHistory && !w.isHabitScope && w.scope != .trash {
          TaskFilterButton(w: w, showFilterPopover: $showingFilters)
          TaskDisplayButton(w: w)
        }
      #else
        Button { showingFilters.toggle() } label: {
          Label(
            "Search filters",
            systemImage: (w.filter.advanced || w.tagFilter != nil)
              ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .haruTooltip(String(localized: "Search filters"))
        .haruAnchoredPopover(id: "phone-filters", isPresented: $showingFilters) {
          SearchActions(w: w) { showingFilters = false }
        }
      #endif
    }
    ToolbarItemGroup(placement: .topBarTrailing) {
      if w.selecting {
        HaruButton("Done") { w.endSelection() }
          .fontWeight(.semibold)
      }
      #if TASKS
        if !w.selecting {
          Button {
            w.show(.focus)
          } label: {
            if let active = w.activeFocusTask, let start = active.focusStart {
              let phases = (try? FocusPhase.plan(active)) ?? []
              TimelineView(.periodic(from: .now, by: 1)) { clock in
                HStack(spacing: 4) {
                  Circle().fill(Kind.tasks.tint).frame(width: 6, height: 6)
                  if let phase = phases.first(where: { $0.end > clock.date }) {
                    Text(phase.end, style: .timer).font(.caption.weight(.semibold).monospacedDigit())
                  } else {
                    Text(start, style: .timer).font(.caption.weight(.semibold).monospacedDigit())
                  }
                }
                .foregroundStyle(Kind.tasks.tint)
              }
            } else if let session = w.standaloneFocus {
              TimelineView(.periodic(from: .now, by: 1)) { clock in
                HStack(spacing: 4) {
                  Circle().fill(Kind.tasks.tint).frame(width: 6, height: 6)
                  if let end = session.endDate, end > clock.date {
                    Text(end, style: .timer).font(.caption.weight(.semibold).monospacedDigit())
                  } else {
                    Text(session.start, style: .timer).font(.caption.weight(.semibold).monospacedDigit())
                  }
                }
                .foregroundStyle(Kind.tasks.tint)
              }
            } else {
              Image(systemName: "timer")
            }
          }
          .haruTooltip(String(localized: "Focus"))
          .accessibilityLabel("Focus")

          Button {
            w.show(.review)
          } label: {
            Image(systemName: "chart.bar")
          }
          .haruTooltip(String(localized: "Review"))
          .accessibilityLabel("Review")
        }
      #endif
      if !w.selecting {
        Button {
          w.openPalette(.search)
        } label: {
          Image(systemName: "magnifyingglass")
        }
        .haruTooltip(String(localized: "Search"))
        .accessibilityLabel("Search")
        .keyboardShortcut("f", modifiers: [.command, .shift])
      }
      HaruActionPopover {
        HaruButton("Commands", systemImage: "command") {
          w.openPalette(.command)
        }
        .keyboardShortcut("k")
        HaruButton("Search", systemImage: "magnifyingglass") {
          w.openPalette(.search)
        }
        if w.scope != .trash && !w.selecting {
          HaruButton("Select", systemImage: "checkmark.circle") { w.selecting = true }
        }
        HaruActionGroup("Navigate") { PhoneNavigation(w: w) { path = [$0] } }
        HaruButton("Sync Now", systemImage: "arrow.triangle.2.circlepath") {
          Task { await session.sync() }
        }
        .disabled(session.busy)
        if let last = session.lastSync {
          Text("Synced \(last.formatted(date: .omitted, time: .standard))")
        }
        Divider()
        HaruActionGroup("Library tools") { LibraryActions(library: w) }
        HaruButton("Settings", systemImage: "gearshape") { w.preferences = true }
        #if JOURNAL
          if !Calendar.current.isDateInToday(w.displayedDay) && w.scope != .trash {
            HaruButton("New entry today", systemImage: "square.and.pencil") {
              w.create(today: true)
              if let id = w.selected { path = [id] }
            }
          }
          if Privacy.shared.enabled {
            HaruButton("Lock Journal", systemImage: "lock") { Privacy.shared.lock() }
          }
        #endif
      } label: {
        Image(systemName: session.busy ? "icloud.and.arrow.down" : "ellipsis.circle")
      }.accessibilityLabel("More actions")
      .haruTooltip(String(localized: "More actions"))
      #if NOTES
        NoteViewMenu(w: w)
      #endif
      #if TASKS
        if !w.selecting {
          HaruButton(verbatim: w.scope == .habits ? String(localized: "New habit") : String(localized: "New task"), systemImage: "plus") {
            w.openComposer()
          }.keyboardShortcut("n")
        }
      #else
        if w.scope == .all && !w.selecting {
          HaruButton(verbatim: "New " + w.kind.singular, systemImage: "square.and.pencil") {
            w.query = ""
            #if JOURNAL
              w.create(today: w.history)
            #else
              w.create()
            #endif
            if let id = w.selected { path = [id] }
          }.keyboardShortcut("n")
        }
      #endif
    }
  }
  #if JOURNAL
    private var journalTab: Destination {
      if w.scope == .trash { return .collection }
      switch w.viewMode {
      case .timeline: return .collection
      case .calendar: return .calendar
      case .media: return .media
      case .maps: return .maps
      }
    }
  #endif
  private var activeList: Destination {
    #if TASKS
      if w.scope == .upcoming && w.group.isEmpty { return .upcoming }
    #endif
    return .collection
  }
  private var navigation: Binding<Destination> {
    Binding(
      get: { tab },
      set: { next in
        #if TASKS
          if next != tab { w.selectedHabitID = nil }
          if next == .upcoming && activeList != .upcoming {
            previousScope = w.scope
            previousProject = w.group
            previousFilter = w.filter
            previousNamedView = w.namedView
            path = []
            w.browse(.upcoming)
          } else if next == .collection && activeList == .upcoming {
            path = []
            w.browse(previousScope == .upcoming ? .today : previousScope, group: previousProject,
                     named: previousNamedView, criteria: previousFilter)
          }
        #elseif JOURNAL
          switch next {
          case .collection: if w.scope != .trash { w.chooseMode(.timeline) }
          case .calendar: w.chooseMode(.calendar)
          case .media: w.chooseMode(.media)
          case .maps: w.chooseMode(.maps)
          default: break
          }
        #endif
        tab = next
      })
  }

  #if TASKS
    private func habitDestination(calendar: Bool) -> Binding<String?> {
      Binding(
        get: { (tab == .calendar) == calendar ? w.selectedHabitID : nil },
        set: { if (tab == .calendar) == calendar { w.selectedHabitID = $0 } }
      )
    }
  #endif

  private var collection: some View {
    #if TASKS
      PhoneWorkspace(w: w, path: $path, habitID: habitDestination(calendar: false), habitPage: habitPage) {
        collectionBody
      }
    #else
      PhoneWorkspace(w: w, path: $path) { collectionBody }
    #endif
  }

  #if TASKS
    private func habitPage(_ id: String) -> AnyView {
      AnyView(Group {
        if let habit = w.selectedHabit { HabitPhonePage(w: w, record: habit).id(id) }
      })
    }
  #endif

  private var collectionBody: some View {
      Group {
        #if TASKS
          if w.scope == .habits {
            VStack {
              HabitWeekControls(anchor: $habitAnchor, count: 3)
              HabitTracker(w: w, anchor: $habitAnchor, count: 3)
            }
          } else if w.layout == .overview, let project = w.currentProject, !w.selecting && w.scope != .trash {
            VStack(alignment: .leading, spacing: 12) {
              ProjectOverviewCanvas(w: w, project: project)
                .id(project.id)
            }.padding(.horizontal)
          } else if !w.isHistory && w.scope != .trash && [.list, .board, .matrix].contains(w.layout) {
            TaskLayouts(w: w, layout: w.selecting ? .list : w.layout, list: { itemList },
                        navigate: { path = [$0.id] })
              .id(w.viewKey)
          } else if let mode = w.layout.reviewMode, (!w.selecting || mode == .timeline) && w.scope != .trash && !w.isHistory {
            VStack(alignment: .leading, spacing: 12) {
              TaskReview(
                w: w,
                mode: mode,
                embeddedOpen: { path = [$0.id] }
              ).id(w.viewKey + "." + w.layout.rawValue)
            }.padding(.horizontal)
          } else {
            VStack(spacing: 0) {
              if w.isHistory {
                HStack(spacing: 8) {
                  HaruSegmentedControl(
                    segments: [
                      .init(Scope.done, title: "Completed"),
                      .init(Scope.canceled, title: "Canceled"),
                      .init(Scope.habitHistory, title: "Habits"),
                      .init(Scope.sessionHistory, title: "Sessions"),
                    ],
                    selection: Binding(
                      get: { w.scope },
                      set: { w.browse($0) }
                    ),
                    expand: true
                  )
                  .accessibilityElement(children: .contain)
                  .accessibilityLabel("History")
                  Button {
                    w.show(.review)
                  } label: {
                    Image(systemName: "chart.bar.doc.horizontal")
                      .font(.system(size: 14, weight: .medium))
                      .foregroundStyle(.secondary)
                      .frame(width: 32, height: 32)
                      .background(HaruColors.primaryTone(opacity: 0.06), in: RoundedRectangle(cornerRadius: 8))
                  }
                  .buttonStyle(.plain)
                  .accessibilityLabel("Weekly review")
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
              }
              if w.scope == .habitHistory {
                HabitHistory(w: w)
              } else if w.scope == .sessionHistory {
                SessionHistory(w: w)
              } else {
                itemList
              }
            }
          }
        #else
          itemList
        #endif
      }
      #if TASKS
        .safeAreaInset(edge: .top, spacing: 0) {
          if w.canUseViews { TaskViewStrip(w: w).padding(.horizontal, 12) }
        }
      #endif
      .onChange(of: w.selecting) { extending = false }
      #if JOURNAL
        .onChange(of: w.day) {
          if path.isEmpty && !w.history, let id = w.selected, w.item(id)?.revision == 0 {
            path = [id]
          }
        }
      #endif
      .scrollContentBackground(.hidden).background(Paper().ignoresSafeArea())
      .listStyle(.plain).scrollDismissesKeyboard(.interactively)
      .refreshable { await session.sync() }
      .navigationTitle(
        showsInlineHeading ? "" : title
      )
      .navigationBarTitleDisplayMode(.inline)
      .safeAreaInset(edge: .bottom) {
        VStack(spacing: 8) {
          #if TASKS
            if w.scope != .trash {
              BatchBar(w: w)
                .animation(.snappy(duration: 0.22), value: w.selecting)
            }
          #else
            if w.scope != .trash {
              SuiteFloatingSelectionBar(library: w, rows: w.visible)
                .animation(.snappy(duration: 0.22), value: w.selecting)
            }
          #endif
        }
      }
      .toolbar { libraryToolbar }
  }

  private var directory: some View {
    NavigationStack {
      List {
        filters
        #if TASKS
          Section {
            destination(String(localized: "History"), icon: "book.closed", selected: w.isHistory) {
              w.browse(.done)
            }
            destination(String(localized: "Trash"), icon: "trash", selected: w.scope == .trash) {
              w.browse(.trash)
            }
          }
        #endif
        #if !JOURNAL
          Section("Tab bar") {
            LabeledContent("Extra tab") {
              HaruSelect(
                label: "Extra tab", selection: favorite, options: extraTabOptions,
                searchable: extraTabOptions.count > 10
              ) { favorite = $0 }
            }
          }
        #endif
        Section("Library") {
          if w.kind != .journal {
            HaruButton("Attachments", systemImage: "paperclip") { w.filesVisible = true }
          }
          #if !NOTES
            HaruButton(verbatim:
              "Manage " + w.kind.primary.label.lowercased() + "s", systemImage: "folder.badge.plus"
            ) { w.managing = w.kind.primary }
          #endif
          HaruButton(verbatim: w.kind.tagPluralTitle, systemImage: "number") { w.managing = .tag }
          HaruButton("Templates", systemImage: "doc.on.doc") { w.managing = .template }
        }
        Section {
          HaruButton("Import and export", systemImage: "arrow.up.arrow.down") { w.transferring = true }
          #if TASKS
            HaruButton("Import TickTick", systemImage: "tray.and.arrow.down") { w.show(.migrate) }
          #endif
          HaruButton("Settings", systemImage: "gearshape") { w.preferences = true }
        }
      }.navigationTitle(w.kind == .tasks ? "Browse" : w.kind == .notes ? "Library" : "Journals")
    }
  }

  private var extraTabOptions: [HaruSelectionOption<String>] {
    var options = [HaruSelectionOption(id: "", title: "None")]
    #if TASKS
      options.append(.init(id: "Focus", title: "Focus"))
      options.append(.init(id: "Matrix", title: "Matrix"))
    #elseif NOTES
      options.append(.init(id: "Pinned", title: "Pinned"))
    #endif
    return options + w.catalog.groups(w.kind.primary).map {
      .init(id: $0.id, title: w.catalog.label($0.id))
    }
  }

  private var favoriteGroup: CollectionRecord? {
    w.catalog.groups(w.kind.primary).first { $0.id == favorite }
  }
  private var extraLabel: String { favoriteGroup?.name ?? favorite }

  @ViewBuilder private var extraTab: some View {
    #if TASKS
      if favorite == "Focus" {
        NavigationStack { FocusSessions(w: w).navigationTitle("Focus") }
      } else if favorite == "Matrix" {
        NavigationStack {
          PriorityMatrix(
            w: w,
            open: {
              path = [$0.id]
              tab = activeList
            }
          )
          .padding(.horizontal).navigationTitle("Matrix · " + title)
        }
      } else {
        shortcuts
      }
    #else
      shortcuts
    #endif
  }
  private var shortcuts: some View {
    NavigationStack {
      List(shortcutItems) { row in
        Button {
          #if NOTES
            w.reveal(row)
          #elseif JOURNAL
            w.journalID = row.collectionID
            w.jump(row.date)
          #else
            w.jump(row)
          #endif
          path = [row.id]
          tab = activeList
        } label: {
          #if JOURNAL
            EntryPreview(w: w, entry: row)
          #else
            CompactItem(w: w, row: row)
          #endif
        }
        .haruTooltip(row.name).buttonStyle(.plain)
      }.listStyle(.plain).navigationTitle(extraLabel)
        .overlay {
          if shortcutItems.isEmpty { ContentUnavailableView("No items", systemImage: "star") }
        }
    }
  }
  private var shortcutItems: [Row] {
    let id = favoriteGroup?.id
    return w.items.filter { row in
      guard !row.trashed else { return false }
      #if TASKS
        return row.collectionID == id && row.canceled == nil && row.completed == nil
      #elseif JOURNAL
        return id == nil ? false : row.collectionID == id
      #else
        return id == nil ? row.pinned : row.collectionID == id
      #endif
    }.sorted { $0.modified > $1.modified }
  }

  private var tabPages: [PhoneTab<Destination>] {
    var pages = [PhoneTab<Destination>]()
    #if TASKS
      let label = w.scope == .today || w.scope == .upcoming ? String(localized: "Today") : String(localized: "Tasks")
      pages.append(.init(.collection, label, "checkmark.circle") {
        if tab != .upcoming { collection }
      })
      pages.append(.init(.upcoming, String(localized: "Upcoming"), "calendar.badge.clock") {
        if tab == .upcoming { collection }
      })
      pages.append(.init(.calendar, String(localized: "Calendar"), "calendar") {
        PhoneWorkspace(w: w, path: .constant([]), habitID: habitDestination(calendar: true), habitPage: habitPage) {
          CalendarPanel(w: w, calendar: calendar)
        }
      })
      pages.append(.init(.directory, String(localized: "Browse"), "square.grid.2x2") { directory })
    #elseif NOTES
      pages.append(.init(.directory, String(localized: "Library"), "books.vertical") { directory })
      pages.append(.init(.collection, String(localized: "Notes"), "note.text") { collection })
    #else
      pages.append(.init(.collection, String(localized: "Timeline"), "list.bullet.rectangle") { collection })
      pages.append(.init(.calendar, String(localized: "Calendar"), "calendar") {
        PhoneWorkspace(w: w, path: $calendarPath, appendLinks: true) {
          JournalCalendar(
            w: w,
            open: { entry in
              w.selectEntry(entry)
              calendarPath = [entry.id]
            },
            write: { date in
              w.create(on: date)
              if let id = w.selected { calendarPath = [id] }
            }
          )
          .navigationTitle("Calendar")
        }
      })
      pages.append(.init(.media, String(localized: "Media"), "photo.on.rectangle") {
        PhoneWorkspace(w: w, path: $mediaPath, appendLinks: true) {
          JournalMedia(w: w) { entry in
            w.selectEntry(entry)
            mediaPath = [entry.id]
          }
          .navigationTitle("Media")
        }
      })
      pages.append(.init(.maps, String(localized: "Maps"), "map") {
        PhoneWorkspace(w: w, path: $mapsPath, appendLinks: true) {
          JournalMaps(w: w) { entry in
            w.selectEntry(entry)
            mapsPath = [entry.id]
          }
          .navigationTitle("Maps")
        }
      })
      pages.append(.init(.directory, String(localized: "Journals"), "books.vertical") { directory })
    #endif
    if !favorite.isEmpty && (favoriteGroup != nil || ["Matrix", "Focus", "Pinned", "Favorites"].contains(favorite)) {
      pages.append(.init(.shortcut, extraLabel, "star") { extraTab })
    }
    return pages
  }

  private var compactDetail: Bool {
    guard sizeClass != .regular else { return false }
    #if TASKS
      if w.selectedHabitID != nil && [.collection, .upcoming, .calendar].contains(tab) { return true }
    #endif
    switch tab {
    case .collection, .upcoming: return !path.isEmpty
    #if JOURNAL
      case .calendar: return !calendarPath.isEmpty
      case .media: return !mediaPath.isEmpty
      case .maps: return !mapsPath.isEmpty
    #endif
    default: return false
    }
  }

  var body: some View {
    PhoneTabs(selection: navigation, tabs: tabPages, hideBar: compactDetail)
    .onChange(of: path) {
      if !path.isEmpty { tab = activeList }
      w.selected = path.last
      w.showingDetail = !path.isEmpty
      #if JOURNAL
        if path.isEmpty && !w.history && w.scope == .all {
          w.history = true
          w.focusBody = nil
        }
      #endif
    }
    .paletteHost(
      mode: $w.paletteMode,
      commandProvider: {
        #if NOTES
          NotesCommandProvider(w: w) { id in
            tab = .collection
            path = [id]
          }
        #elseif TASKS
          TasksCommandProvider(
            w: w,
            onOpenTask: { id in
              tab = activeList
              path = [id]
            },
            onFocusCapture: {
              w.openComposer()
            }
          )
        #else
          JournalCommandProvider(
            w: w,
            onOpenEntry: { id in
              tab = .collection
              path = [id]
            },
            onSelectMode: { mode in
              switch mode {
              case .timeline: tab = .collection
              case .calendar: tab = .calendar
              case .media: tab = .media
              case .maps: tab = .maps
              }
            }
          )
        #endif
      },
      searchProvider: {
        #if NOTES
          NotesSearchProvider(w: w) { id in
            tab = .collection
            path = [id]
          }
        #elseif TASKS
          TasksSearchProvider(w: w) { id in
            tab = activeList
            path = [id]
          }
        #else
          JournalSearchProvider(
            w: w,
            onOpenEntry: { id in
              tab = .collection
              path = [id]
            },
            onSelectMode: { mode in
              switch mode {
              case .timeline: tab = .collection
              case .calendar: tab = .calendar
              case .media: tab = .media
              case .maps: tab = .maps
              }
            }
          )
        #endif
      }
    )
    #if NOTES
      .sheet(item: $w.openBoardTarget) { NoteBoard(w: w, id: $0.id).haruTooltipHost() }
      .sheet(
        isPresented: Binding(
          get: { w.openGraphTarget != nil },
          set: { if !$0 { w.openGraphTarget = nil } }
        )
      ) {
        if let target = w.openGraphTarget {
          GraphSheet(w: w, focus: target, projection: .backlinks).haruTooltipHost()
        }
      }
    #endif

    #if TASKS
      .taskComposerHost(w)
      .onKeyPress(keys: ["n"]) { key in
        guard key.modifiers == .command else { return .ignored }
        w.openComposer()
        return .handled
      }
      .onChange(of: w.notificationTarget, initial: true) {
        if let id = w.notificationTarget {
          path = [id]
          w.notificationTarget = nil
        }
      }
      .sheet(item: $w.repeatProject) { group in RepeatEditor(w: w, group: group).haruTooltipHost() }
      .onKeyPress(phases: [.down, .repeat]) { key in
        guard path.isEmpty, w.paletteMode == nil, !w.composer.isPresented else { return .ignored }
        return w.handleKey(key)
      }
      .taskPanels(w)
      .sheet(item: $w.review) { mode in TaskReview(w: w, mode: mode).haruTooltipHost() }
    #endif
    .transaction { if reduceMotion { $0.disablesAnimations = true } }
    .onChange(of: w.visitNumber) {
      let restored = w.returningToList ? [] : (w.selected.map { [$0] } ?? [])
      #if JOURNAL
        tab = journalTab
        switch tab {
        case .calendar: calendarPath = restored
        case .media: mediaPath = restored
        case .maps: mapsPath = restored
        default: path = restored
        }
      #else
        tab = activeList
        path = restored
      #endif
    }
    .modifier(LibraryPlaces(w: w))
    .dailyBackups(w)
    .sheet(item: $w.editingSearch) { record in SearchFilters(library: w, record: record).haruTooltipHost() }
    #if JOURNAL
      .onAppear {
        guard !resumed, path.isEmpty, w.ready else { return }
        resumed = true
        tab = journalTab
        w.history = true
        w.focusBody = nil
        w.selected = nil
      }
      .onChange(of: w.query) { old, new in
        if old.isEmpty && !new.isEmpty {
          searchedFromDay = !w.history
          w.history = true
        }
        if new.isEmpty && searchedFromDay {
          w.history = false
          searchedFromDay = false
        }
      }
      .onChange(of: calendarPath) { if tab == .calendar { w.showingDetail = !calendarPath.isEmpty } }
      .onChange(of: mediaPath) { if tab == .media { w.showingDetail = !mediaPath.isEmpty } }
      .onChange(of: mapsPath) { if tab == .maps { w.showingDetail = !mapsPath.isEmpty } }
      .onChange(of: w.reviewTarget) {
        if let id = w.reviewTarget {
          switch tab {
          case .calendar: calendarPath = [id]
          case .media: mediaPath = [id]
          case .maps: mapsPath = [id]
          default: path = [id]
          }
          w.reviewTarget = nil
        }
      }
    #endif
    .captureShortcuts(w)
    #if TASKS
      .onAppear {
        if !resumed && w.scope == .all && w.group.isEmpty && w.selected == nil
          && !w.filter.hasCriteria && w.namedView == nil
        {
          w.browse(.today)
        }
        resumed = true
        WatchCompanion.shared.start(w)
      }
    #endif
    .sheet(isPresented: $w.exchanging) {
      CaptureComposer(w: w) { row in path = [row.id] }.haruTooltipHost()
    }
    .sheet(isPresented: $w.preferences) {
      NavigationStack {
        LibrarySettings(library: w) {
          #if targetEnvironment(simulator)
            Text("iCloud sync is unavailable in the simulator.")
          #else
            SyncStatusRow(busy: session.busy, lastSync: session.lastSync, problem: session.problem) {
              Task { await session.sync() }
            }.disabled(!w.ready)
          #endif
        }.navigationTitle("Settings").toolbar { HaruButton("Done") { w.preferences = false } }
      }.haruTooltipHost()
    }
    .sheet(isPresented: $w.transferring) {
      TextExchange(
        w: w,
        rows: w.visible.filter { !$0.trashed && (!w.selecting || w.selection.contains($0.id)) }
      ) { row in path = [row.id] }.haruTooltipHost()
    }
    .sheet(isPresented: $w.filesVisible) {
      AttachmentBrowser(library: w) { row in path = [row.id] }.haruTooltipHost()
    }
    .sheet(item: $w.managing) { kind in
      CollectionEditor(domain: w.kind, kind: kind, catalog: w.catalog, error: w.error, save: w.saveGroup).haruTooltipHost()
    }
    #if NOTES
      .onChange(of: w.selected) {
        if let id = w.selected, !w.returningToList, !path.isEmpty, id != path.last {
          if let i = path.lastIndex(of: id) {
            path = Array(path.prefix(i + 1))
          } else {
            path.append(id)
          }
        }
      }
    #elseif TASKS
      .onChange(of: w.graphFocus) {
        if w.graphFocus != nil { path = [] }
      }
      .onChange(of: w.selected) {
        if let id = w.selected, !w.returningToList, id != path.last {
          tab = activeList
          path = [id]
        }
      }
    #endif
    .onOpenURL { url in
      resumed = true
      if url.host == "capture", url.scheme == w.kind.scheme {
        w.exchanging = true
        return
      }
      #if TASKS
        if url.host == "habits", url.scheme == w.kind.scheme { tab = .collection; path = [] }
      #endif
      w.receive(url)
      #if JOURNAL
        if let id = w.selected {
          tab = .collection
          switch tab {
          case .calendar: calendarPath = [id]
          case .media: mediaPath = [id]
          case .maps: mapsPath = [id]
          default: path = [id]
          }
          w.reviewTarget = nil
        }
      #else
        if let id = w.selected, id != path.last { path.append(id) }
      #endif
    }
    .environment(w.feedback)
    .haruFeedbackHost(w.feedback, bottomOffset: w.selecting ? 64 : 8)
    .onChange(of: session.problem) { _, problem in
      if let problem, !problem.isEmpty {
        w.feedback.post(
          .rawSystemError(id: "phone.sync", problem) { [weak library = w, weak phoneSession = session] in
            library?.retry()
            Task { await phoneSession?.sync() }
          })
      } else {
        w.feedback.clearOperation(id: "phone.sync")
      }
    }
  }
  var title: String {
    #if TASKS
      if w.isHistory { return String(localized: "History") }
      if let project = w.currentProject { return project.name }
      return w.group.isEmpty
        ? (w.scope == .all ? String(localized: "Tasks") : w.scope.label) : w.catalog.label(w.group)
    #elseif NOTES
      return w.group.isEmpty
        ? (w.scope == .trash ? String(localized: "Trash") : String(localized: "Notes"))
        : w.catalog.label(w.group)
    #else
      if w.scope == .trash { return String(localized: "Recently Deleted") }
      if let id = w.journalID { return w.catalog.label(id) }
      return String(localized: "Timeline")
    #endif
  }
  private var canClearFilters: Bool {
    #if TASKS
      w.hasActiveFilter
    #else
      w.filter != SearchFilter()
    #endif
  }

  var emptyTitle: String {
    #if NOTES
      return w.emptyTitle
    #else
      #if !TASKS
        if w.filter != SearchFilter() { return "No matches" }
      #endif
      if w.scope == .trash { return "Recently Deleted is empty" }
      #if TASKS
        return w.emptyTitle
      #else
        return "No entries"
      #endif
    #endif
  }
  var symbol: String {
    w.kind == .tasks ? "checkmark.circle" : w.kind == .notes ? "note.text" : "book"
  }

  private func destination(
    _ name: String, icon: String, selected: Bool, action: @escaping () -> Void
  ) -> some View {
    PhoneBrowseRow(title: name, icon: icon, tint: w.kind.tint, selected: selected) {
      path = []
      action()
      #if JOURNAL
        calendarPath = []
        mediaPath = []
        mapsPath = []
        tab = journalTab
      #else
        tab = activeList
      #endif
    }
    .alignmentGuide(.listRowSeparatorLeading) { _ in 36 }
  }
  #if TASKS
    private func destinationIcon(_ scope: Scope) -> String {
      switch scope {
      case .habits, .habitHistory: "repeat.circle"
      case .sessionHistory: "timer"
      case .all: "square.stack"
      case .inbox: "tray"
      case .today: "sun.max"
      case .upcoming: "calendar"
      case .canceled: "xmark.circle"
      case .done: "checkmark.circle"
      case .trash: "trash"
      }
    }
  #endif

  #if JOURNAL
    private func entries(in journal: String? = nil, trash: Bool = false) {
      if trash {
        w.history = true
        w.journalID = nil
        w.browse(.trash)
      } else {
        w.selectJournal(journal)
      }
    }
  #endif

  @ViewBuilder var filters: some View {
    Section(w.kind.rawValue) {
      #if TASKS
        ForEach(
          [Scope.inbox, .today, .upcoming, .all, .habits], id: \.rawValue
        ) { scope in
          destination(
            scope.label, icon: destinationIcon(scope),
            selected: w.namedView == nil && w.group.isEmpty && w.scope == scope
          ) {
            w.browse(scope)
          }
        }
      #elseif NOTES
        destination(
          String(localized: "All Notes"), icon: "note.text",
          selected: w.scope == .all && w.group.isEmpty && w.filter == SearchFilter()
        ) {
          w.browse()
        }
        destination("Pinned", icon: "pin", selected: w.namedView == "pinned") {
          w.openNamedView("pinned", criteria: SearchFilter(starred: true))
        }
        destination(String(localized: "Trash"), icon: "trash", selected: w.scope == .trash) { w.browse(.trash) }
      #else
        let allJournals = w.scope == .all && w.journalID == nil && w.namedView == nil
        destination(
          "All Journals", icon: "books.vertical",
          selected: allJournals
        ) {
          entries()
        }
      #endif
    }
    #if !TASKS
      let saved = w.catalog.groups(.search)
      if !saved.isEmpty {
        Section("Saved views") {
          ForEach(saved) { record in
            destination(record.name, icon: "star", selected: w.namedView == "search." + record.id) {
              guard let f = record.filter else { return }
              w.openNamedView("search." + record.id, criteria: f)
            }
          }
        }
      }
      let tags = w.catalog.groups(.tag)
      if !tags.isEmpty {
        Section("Tags") {
          ForEach(tags) { tag in
            destination(tag.name, icon: "number", selected: w.namedView == "tag." + tag.id) {
              w.openNamedView("tag." + tag.id, criteria: SearchFilter(tag: tag.id))
            }
          }
        }
      }
    #endif
    #if NOTES
      let groups = w.folderRecords
      Section {
        if creatingFolder {
          HStack(spacing: 10) {
            Image(systemName: "folder").foregroundStyle(.tint)
            TextField("Folder name", text: $newFolderName)
              .focused($newFolderFocused)
              .submitLabel(.done)
              .onSubmit {
                let trimmed = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                creatingFolder = false
                newFolderName = ""
                if !trimmed.isEmpty, let created = w.createFolder(named: trimmed) {
                  path = []
                  w.tagFilter = nil
                  w.browse(.all, group: created.id)
                  tab = activeList
                }
              }
            HaruButton("Cancel", systemImage: "xmark.circle.fill") {
              creatingFolder = false
              newFolderName = ""
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
          }
        }
        ForEach(groups) { group in
          if renamingFolderID == group.id {
            HStack(spacing: 10) {
              Image(systemName: "folder").foregroundStyle(.tint)
              TextField("Folder name", text: $renameFolderText)
                .focused($renameFolderFocused)
                .submitLabel(.done)
                .onSubmit {
                  let trimmed = renameFolderText.trimmingCharacters(in: .whitespacesAndNewlines)
                  renamingFolderID = nil
                  renameFolderText = ""
                  if !trimmed.isEmpty { _ = w.renameFolder(group, to: trimmed) }
                }
              HaruButton("Cancel", systemImage: "xmark.circle.fill") {
                renamingFolderID = nil
                renameFolderText = ""
              }
              .labelStyle(.iconOnly)
              .buttonStyle(.plain)
              .foregroundStyle(.secondary)
            }
          } else {
            destination(w.catalog.label(group.id), icon: "folder", selected: w.group == group.id) {
              w.browse(.all, group: group.id)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
              Button("Delete", systemImage: "trash", role: .destructive) {
                deletingFolder = group
              }
              Button("Rename", systemImage: "pencil") {
                creatingFolder = false
                renameFolderText = group.name
                renamingFolderID = group.id
                DispatchQueue.main.async { renameFolderFocused = true }
              }
              .tint(HaruColors.statusWaiting)
            }
            .haruContextMenu {
              HaruButton("Rename", systemImage: "pencil") {
                creatingFolder = false
                renameFolderText = group.name
                renamingFolderID = group.id
                DispatchQueue.main.async { renameFolderFocused = true }
              }
              HaruButton("Delete Folder", systemImage: "trash", role: .destructive) {
                deletingFolder = group
              }
            }
          }
        }
      } header: {
        HStack {
          Text("Folders")
          Spacer()
          Button {
            renamingFolderID = nil
            newFolderName = ""
            withAnimation(.snappy(duration: 0.16)) { creatingFolder = true }
            DispatchQueue.main.async { newFolderFocused = true }
          } label: {
            Image(systemName: "plus")
              .font(.callout.weight(.semibold))
          }
          .haruTooltip(String(localized: "New folder"))
          .buttonStyle(.plain)
          .accessibilityLabel("New folder")
        }
      }
      .confirmationDialog(
        "Delete “\(deletingFolder?.name ?? "Folder")”?",
        isPresented: Binding(
          get: { deletingFolder != nil },
          set: { if !$0 { deletingFolder = nil } }
        ),
        titleVisibility: .visible
      ) {
        Button("Delete Folder", role: .destructive) {
          if let folder = deletingFolder { _ = w.deleteFolder(folder) }
          deletingFolder = nil
        }
        Button("Cancel", role: .cancel) { deletingFolder = nil }
      } message: {
        Text("Notes inside this folder will remain in All Notes.")
      }
    #elseif JOURNAL
      if w.scope != .trash {
        Section("Display options") {
          Button("Use as Default for Journals") { w.useViewAsDefault() }
          Button("Reset View to Default") {
            w.resetView()
            tab = journalTab
          }
        }
      }
      let groups = w.catalog.groups(.journal)
      if !groups.isEmpty {
        Section("Journals") {
          ForEach(groups) { group in
            destination(
              w.catalog.label(group.id), icon: "folder",
              selected: w.journalID == group.id && w.scope == .all
            ) {
              entries(in: group.id)
            }
          }
        }
      }
    #else
      Section {
        if creatingProject {
          phoneProjectField()
        }
        phoneListOutline
      } header: {
        HStack {
          Text("Lists")
          Spacer()
          Button {
            newListParentID = nil
            showNewListSheet = true
          } label: {
            Image(systemName: "plus")
              .font(.callout.weight(.semibold))
          }
          .haruTooltip(String(localized: "New list"))
          .buttonStyle(.plain)
          .accessibilityLabel("New list")
        }
      }
      .sheet(isPresented: $showNewListSheet) {
        NewListSheet(w: w, initialParentID: newListParentID) { created in
          path = []
          w.tagFilter = nil
          w.browse(.all, group: created.id)
          tab = activeList
        }.haruTooltipHost()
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
    #endif
  }
  #if TASKS
    private var phoneListOutline: some View {
      ForEach(PhoneListEntry.visible(in: w)) { entry in
        let list = entry.list
        let editing = renameTarget == .sidebar(list.id)
        HStack(spacing: 6) {
          PhoneBrowseRow(
            title: list.name, icon: list.listIconName, tint: list.listTintColor, selected: w.group == list.id,
            expanded: entry.expanded,
            toggle: entry.hasChildren ? {
              withAnimation(.snappy(duration: 0.16)) { w.toggleListExpanded(list.id) }
            } : nil,
            editIcon: { appearanceList = list }, editing: editing
          ) {
            path = []
            w.tagFilter = nil
            w.browse(.all, group: list.id)
            tab = activeList
          }
          .frame(width: editing ? 52 : nil)
          if editing {
            ListRenameField(w: w, list: list, target: .sidebar(list.id), selection: $renameTarget)
          }
        }
        .padding(.leading, CGFloat(entry.depth) * 14)
        .haruContextMenu {
          ProjectActionMenu(
            w: w,
            group: list,
            onNewTask: { target in
              w.browse(.all, group: target.id)
              w.openComposer()
            },
            onNewChildList: { target in
              newListParentID = target.id
              showNewListSheet = true
            },
            onRename: { renameTarget = .sidebar($0.id) },
            onAppearance: { appearanceList = $0 },
            onMove: { movingList = $0 },
            onDelete: { target in
              if !w.catalog.listChildren(of: target.id).isEmpty {
                deletingParentList = target
              } else {
                _ = w.deleteProject(target)
              }
            }
          )
        }
      }
    }
    private func phoneProjectField() -> some View {
      HStack(spacing: 10) {
        Image(systemName: "folder").foregroundStyle(.tint)
        TextField("Project name", text: $newProjectName)
          .focused($newProjectFocused)
          .submitLabel(.done)
          .onSubmit {
            let trimmed = newProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
            creatingProject = false
            newProjectName = ""
            if !trimmed.isEmpty, let created = w.createProject(named: trimmed) {
              path = []
              w.tagFilter = nil
              w.browse(.all, group: created.id)
              tab = activeList
            }
          }
        HaruButton("Cancel", systemImage: "xmark.circle.fill") {
          creatingProject = false
          newProjectName = ""
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
      }
    }
  #endif
}
typealias ViewState<Value> = SwiftUI.State<Value>

#if TASKS
  import UserNotifications
  extension PhoneSession: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
      _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }
    nonisolated func userNotificationCenter(
      _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
      guard let value = ReminderResponse(response) else { return }
      await MainActor.run { value.apply(self.library) }
    }
  }
#endif
