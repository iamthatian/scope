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
      library.reload()
      library.refresh()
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
          let request = try Storage.Request(library.kind, "libraryStatus")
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
      problem = nil
      await cloud.syncNow()
      if problem == nil, await cloud.isBound {
        lastSync = Date()
        #if DEBUG
          if let request = try? Storage.Request(library.kind, "libraryStatus"),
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
    Button("Back", systemImage: "chevron.backward") { w.travel(back: true, in: w.visible) }
      .keyboardShortcut("[").disabled(!w.canGoBack)
    Button("Forward", systemImage: "chevron.forward") { w.travel(back: false, in: w.visible) }
      .keyboardShortcut("]").disabled(!w.canGoForward)
    Button("Previous item") { step(-1) }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
    Button("Next item") { step(1) }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
    ChangeCommands(library: w)
  }
}

struct PhoneHome: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var typeSize
  @ObservedObject var w: AppModel
  @ObservedObject var session: PhoneSession
  @ViewState private var path = [UUID]()
  @ViewState private var headingVisible = false
  @ViewState private var searching = false
  @ViewState private var extending = false
  @ViewState private var resumed = false
  @ViewState private var searchedFromDay = false
  #if TASKS
    @StateObject private var calendar = AppleCalendar()
    @ViewState private var showCalendar = false
    @FocusState private var capturing: Bool
  #endif
  private var itemList: some View {
    List {
      if searching && !w.query.isEmpty { SearchSuggestions(library: w) }
      if !searching && !w.selecting && w.query.isEmpty {
        CompactHeading(w: w, title: title)
          .onAppear { headingVisible = true }
          .onDisappear { headingVisible = false }
          .listRowSeparator(.hidden).listRowBackground(Color.clear)
      }
      if w.selecting {
        #if TASKS
          BatchBar(w: w)
        #else
          SelectionTools(library: w, rows: w.visible)
        #endif
        if !w.selection.isEmpty {
          Button(
            extending ? "Tap the last item in the range" : "Select a range",
            systemImage: "arrow.up.and.down"
          ) {
            extending.toggle()
          }
        }
      }
      #if TASKS
        if w.canCapture {
          HStack {
            if let project = w.currentProject { ProjectOptions(w: w, group: project) }
            QuickTaskField(w: w).lineLimit(1...4)
              .focused($capturing).submitLabel(.done).onSubmit(add)
              .onKeyPress(.return) {
                add()
                return .handled
              }
              .onChange(of: w.capture) {
                if w.capture.hasSuffix("\n"),
                  !w.capture.dropLast().contains(where: { $0.isNewline })
                {
                  add()
                } else if w.capture.contains(where: { $0.isNewline }), !w.proposing {
                  w.create(w.capture)
                }
              }
            NewFromTemplate(w:w)
            Button(action: add) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
              .accessibilityLabel("Add task")
              .disabled(w.capture.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
              .buttonStyle(.borderless)
          }
          .padding(.horizontal, 12).padding(.vertical, 6)
          .background(Kind.tasks.tint.opacity(0.10), in: .rect(cornerRadius: 14))
          .listRowSeparator(.hidden).listRowBackground(Color.clear)
          if !w.capture.isEmpty {
            CaptureSuggestions(w: w).listRowSeparator(.hidden).listRowBackground(Color.clear)
          }
          if w.scope == .upcoming { CaptureDate(w: w).listRowBackground(Color.clear) }
        }
      #endif
      if w.visible.isEmpty && !w.hasMoreSearch && !w.searchLoading {
        ContentUnavailableView {
          Label(emptyTitle, systemImage: symbol)
        } actions: {
          if w.filter != SearchFilter() {
            Button("Clear filters") { w.filter = SearchFilter() }
          } else if w.scope == .trash {
            Button("Back to " + (w.kind == .journal ? "entries" : w.kind.rawValue.lowercased())) {
              w.browse()
            }
          }
          #if NOTES
            if w.scope == .archive && w.filter == SearchFilter() {
              Button("Back to all notes") { w.browse() }
            }
          #endif
        }.listRowSeparator(.hidden).listRowBackground(Color.clear)
      }
      #if TASKS
        ForEach(w.sections) { section in
          if let label=section.label {Text(label).font(.headline).listRowBackground(Color.clear)}
          if let day = section.day {
            Text(day, format: .dateTime.weekday(.wide).month().day())
              .font(.headline).accessibilityAddTraits(.isHeader).listRowBackground(Color.clear)
          }
          ForEach(section.rows) { row in
            item(row).background(PhoneListViewport(library: w, visit: w.visitNumber))
          }
        }
      #else
        ForEach(w.visible) { row in
          item(row).background(PhoneListViewport(library: w, visit: w.visitNumber))
        }
      #endif
      SearchContinuation(library: w)
    }
  }
  @ViewBuilder private func item(_ row: Row) -> some View {
    if w.selecting {
      Button {
        if extending {
          w.selectRange(to: row.id, in: w.visible)
          extending = false
        } else {
          w.choose(row.id)
        }
      } label: {
        Label(
          row.name, systemImage: w.selection.contains(row.id) ? "checkmark.circle.fill" : "circle")
      }.listRowBackground(w.selection.contains(row.id) ? w.kind.tint.opacity(0.14) : Color.clear)
        .accessibilityAddTraits(w.selection.contains(row.id) ? .isSelected : [])
        .contextMenu {
          Button("Select through here") { w.selectRange(to: row.id, in: w.visible) }
        }
    } else {
      HStack(alignment: .center, spacing: 12) {
        #if TASKS
          Button {
            w.toggle(row)
          } label: {
            Image(systemName: row.completed == nil ? "circle" : "checkmark.circle.fill").font(
              .title2
            )
            .frame(minWidth: 44, minHeight: 44)
          }.buttonStyle(.borderless).disabled(row.trashed || row.canceled != nil)
            .accessibilityLabel(
              row.completed == nil ? "Complete " + row.name : "Reopen " + row.name)
        #endif
        #if TASKS
        TaskProgress(w:w,row:row)
        #endif
        NavigationLink(value: row.id) {
          CompactItem(w: w, row: row)
        }
      }.referenceTarget(w, row)
        #if TASKS
        .padding(.leading,CGFloat(min(4,w.plan.depth[row.id.uuidString] ?? 0))*12)
        .listRowBackground(w.highlighted==row.id ? Kind.tasks.tint.opacity(0.12):Color.clear)
        #else
        .listRowBackground(Color.clear)
        #endif
        .swipeActions(allowsFullSwipe: false)
      {
        Button(
          row.trashed ? "Restore" : "Trash",
          systemImage: row.trashed ? "arrow.uturn.backward" : "trash"
        ) { w.trash(row) }.tint(row.trashed ? .green : .red)
        #if NOTES
          if !row.trashed {
            Button(row.archived == true ? "Unarchive" : "Archive", systemImage: "archivebox") {
              w.archive(row)
            }.tint(.orange)
          }
        #endif
      }
    }
  }
  @ToolbarContentBuilder private var libraryToolbar: some ToolbarContent {
    ToolbarItemGroup(placement: .topBarLeading) {
      Menu {
        filters
      } label: {
        Label("Browse", systemImage: "sidebar.left").labelStyle(.titleAndIcon)
      }
      Menu {
        SearchActions(w: w)
        if w.filter != SearchFilter() { Button("Clear filters") { w.filter = SearchFilter() } }
      } label: {
        Label(
          "Search filters",
          systemImage: (w.filter.advanced || w.tagFilter != nil)
            ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
      }
    }
    ToolbarItemGroup(placement: .topBarTrailing) {
      Menu {
        Button("Search", systemImage: "magnifyingglass") { searching = true }.keyboardShortcut("f")
        if w.scope != .trash && !w.selecting {
          Button("Select", systemImage: "checkmark.circle") { w.selecting = true }
        }
        PhoneNavigation(w: w) { path = [$0] }
        Button("Sync Now", systemImage: "arrow.triangle.2.circlepath") {
          Task { await session.sync() }
        }
        .disabled(session.busy)
        if let last = session.lastSync {
          Text("Synced \(last.formatted(date: .omitted, time: .standard))")
        }
        #if TASKS
          Button("Commands",systemImage:"command"){w.present(.commands)}.keyboardShortcut("k")
          ForEach(ReviewView.allCases) { mode in Button(mode.rawValue) { w.review = mode } }
          Button("Apple Calendar", systemImage: "calendar") { showCalendar = true }
        #endif
        #if JOURNAL
          Button("Review and statistics", systemImage: "chart.bar") { w.reviewing = true }
        #endif
        Divider()
        LibraryActions(library: w)
        Button("Settings", systemImage: "gearshape") { w.preferences = true }
        #if JOURNAL
          if !Calendar.current.isDateInToday(w.displayedDay) && w.scope != .trash {
            Button("New entry today", systemImage: "square.and.pencil") {
              w.create(today: true)
              if let id = w.selected { path = [id] }
            }
          }
          if Privacy.shared.enabled {
            Button("Lock Journal", systemImage: "lock") { Privacy.shared.lock() }
          }
        #endif
      } label: {
        Image(systemName: session.busy ? "icloud.and.arrow.down" : "ellipsis.circle")
      }.accessibilityLabel("More actions")
      #if !TASKS
        if w.scope == .all && !w.selecting {
          Button("New " + w.kind.singular, systemImage: "square.and.pencil") {
            w.query = ""
            w.create()
            if let id = w.selected { path = [id] }
          }.keyboardShortcut("n")
        }
      #endif
    }
  }
  var body: some View {
    NavigationStack(path: $path) {
      itemList
        .onChange(of: w.selecting) { extending = false }
        .onChange(of: path) {
          w.selected = path.last
          w.showingDetail = !path.isEmpty
        }
        .onChange(of: searching) { w.searchActive = searching }
        #if JOURNAL
          .onChange(of: w.day) {
            if path.isEmpty && !w.history, let id = w.selected, w.item(id)?.revision == 0 {
              path = [id]
            }
          }
        #endif
        .scrollContentBackground(.hidden).background(Paper().ignoresSafeArea())
        .listStyle(.plain).scrollDismissesKeyboard(.interactively)
        .searchable(text: $w.searchText, isPresented: $searching, prompt: "Search " + w.kind.rawValue)
        .refreshable { await session.sync() }
        .navigationTitle(
          headingVisible && !searching && !w.selecting && w.query.isEmpty ? "" : title
        )
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: UUID.self) { id in
          PhoneDetail(w: w, id: id) { path = [$0] }.id(id)
        }
        .toolbar { libraryToolbar }
        #if TASKS
          .onKeyPress(keys: ["n"]) { key in
            guard key.modifiers == .command else { return .ignored }
            w.create()
            capturing = true
            return .handled
          }
          .onChange(of: w.captureRequest) { capturing = true }
          .onChange(of: w.notificationTarget, initial: true) {
            if let id = w.notificationTarget {
              path = [id]
              w.notificationTarget = nil
            }
          }
          .sheet(item: $w.repeatProject) { group in RepeatEditor(w: w, group: group) }
          .onKeyPress(phases:[.down,.repeat]){key in
            guard path.isEmpty,!searching,!capturing else{return .ignored}
            return w.handleKey(key)
          }
          .taskPanels(w)
          .sheet(item: $w.review) { mode in TaskReview(w: w, mode: mode) }
          .sheet(isPresented: $showCalendar) {
            NavigationStack {
              CalendarPanel(w: w, calendar: calendar).padding().toolbar {
                Button("Done") { showCalendar = false }
              }
            }
          }
          .confirmationDialog("Add these tasks?", isPresented: $w.proposing) {
            Button("Add \(w.proposed.count) tasks") { w.captureRows(w.proposed) }
            Button("Create one task") { w.captureRows([w.capture]) }
          }
        #endif
    }
    .transaction { if reduceMotion { $0.disablesAnimations = true } }
    .onChange(of: w.visitNumber) {
      path = w.returningToList ? [] : (w.selected.map { [$0] } ?? [])
      searching = path.isEmpty && w.searchActive
    }
    .dailyBackups(w)
    .sheet(item: $w.editingSearch) { record in SearchFilters(library: w, record: record) }
    #if JOURNAL
      .onAppear {
        guard !resumed, path.isEmpty, w.ready else { return }
        resumed = true
        w.resumeDay()
        if let id = w.selected { path = [id] }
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
      .sheet(isPresented: $w.reviewing) { JournalReview(w: w) }
      .onChange(of: w.reviewTarget) {
        if let id = w.reviewTarget {
          path = [id]
          w.reviewTarget = nil
        }
      }
    #endif
    .captureShortcuts(w)
    #if TASKS
      .onAppear { WatchCompanion.shared.start(w) }
    #endif
    .sheet(isPresented: $w.exchanging) {
      CaptureComposer(w: w) { row in path = [row.id] }
    }
    .sheet(isPresented: $w.preferences) {
      NavigationStack {
        LibrarySettings(library: w) {
          Button("Sync now") { Task { await session.sync() } }.disabled(session.busy)
          if let last = session.lastSync { Text("Last synced " + last.formatted()) }
          if let problem = session.problem { Text(problem).foregroundStyle(.red) }
        }.navigationTitle("Settings").toolbar { Button("Done") { w.preferences = false } }
      }
    }
    .sheet(isPresented: $w.transferring) {
      TextExchange(
        w: w, 
        rows: w.visible.filter { !$0.trashed && (!w.selecting || w.selection.contains($0.id)) }
      ) { row in path = [row.id] }
    }
    .sheet(isPresented: $w.filesVisible) {
      AttachmentBrowser(library: w) { row in path = [row.id] }
    }
    .sheet(item: $w.managing) { kind in
      CollectionEditor(kind: kind, catalog: w.catalog, error: w.error, save: w.saveGroup)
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
      .onChange(of: w.selected) {
        if let id = w.selected, !w.returningToList, id != path.last {
          showCalendar = false
          path = [id]
        }
      }
    #endif
    .onOpenURL { url in
      resumed = true
      if url.host == "capture", url.scheme == w.kind.scheme { w.exchanging = true; return }
      w.receive(url)
      if let id = w.selected, id != path.last { path.append(id) }
    }
    #if TASKS
      .safeAreaInset(edge: .bottom) {
        if let previous = w.lastToggle, w.actionName == "toggle", !w.redoing {
          HStack {
            Text(previous.name).lineLimit(1)
            Spacer()
            Button("Undo") { w.undoToggle() }
            Button("Dismiss", systemImage: "xmark") { w.lastToggle = nil }.labelStyle(.iconOnly)
          }.padding().background(.regularMaterial)
        }
      }
    #endif
    .safeAreaInset(edge: .top) {
      if let message = w.error ?? session.problem {
        HStack {
          Text(message).font(.footnote)
          Spacer()
          Button("Retry") {
            w.retry()
            Task { await session.sync() }
          }
        }
        .padding().background(.regularMaterial)
      }
    }
  }
  #if TASKS
    func add() {
      let title = w.capture.trimmingCharacters(in: .whitespacesAndNewlines)
      if !title.isEmpty { w.create(title) }
    }
  #endif
  var title: String {
    #if TASKS
      return w.group.isEmpty
        ? (w.scope == .all ? "Tasks" : w.scope.rawValue) : w.catalog.label(w.group)
    #elseif NOTES
      return w.group.isEmpty
        ? (w.scope == .all ? "Notes" : w.scope == .trash ? "Trash" : "Archive")
        : w.catalog.label(w.group)
    #else
      if w.scope == .trash { return "Trash" }
      if let id = w.journalID { return w.catalog.label(id) }
      if w.history && w.favoritesOnly { return "Favorites" }
      return w.history ? "Entries" : "Journal"
    #endif
  }
  var emptyTitle: String {
    #if NOTES
      return w.emptyTitle
    #else
      if w.filter != SearchFilter() { return "No matches" }
      if w.scope == .trash { return "Trash is empty" }
      #if TASKS
        return w.emptyTitle
      #else
        return w.history && w.favoritesOnly ? "No favorite entries" : "No entries"
      #endif
    #endif
  }
  var symbol: String {
    w.kind == .tasks ? "checkmark.circle" : w.kind == .notes ? "note.text" : "book"
  }
  private func destination(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      if selected { Label(name, systemImage: "checkmark") } else { Text(name) }
    }.accessibilityAddTraits(selected ? .isSelected : [])
  }

  #if JOURNAL
    private func entries(in journal: String? = nil, favorites: Bool = false, trash: Bool = false) {
      w.history = true
      w.journalID = journal
      w.favoritesOnly = favorites
      w.onThisDay = false
      w.browse(trash ? .trash : .all)
    }
  #endif

  @ViewBuilder var filters: some View {
    #if TASKS
      ForEach(Scope.allCases, id: \.rawValue) { scope in
        destination(scope.rawValue, selected: w.group.isEmpty && w.area == nil && w.scope == scope) {
          w.browse(scope)
        }
      }
    #elseif NOTES
      destination("All Notes", selected: w.scope == .all && w.group.isEmpty) { w.browse() }
      destination("Archive", selected: w.scope == .archive) { w.browse(.archive) }
      destination("Trash", selected: w.scope == .trash) { w.browse(.trash) }
    #else
      let allJournals = w.scope == .all && w.journalID == nil
      destination("Today", selected: allJournals && !w.history && Calendar.current.isDateInToday(w.day)) {
        w.journalID = nil
        w.favoritesOnly = false
        w.onThisDay = false
        w.jump(Date())
      }
      destination("All Entries", selected: allJournals && w.history && !w.favoritesOnly && !w.onThisDay) {
        entries()
      }
      destination("Favorites", selected: allJournals && w.history && w.favoritesOnly) {
        entries(favorites: true)
      }
      destination("Trash", selected: w.scope == .trash) { entries(trash: true) }
    #endif
    Divider()
    ForEach(w.catalog.groups(w.kind.primary)) { group in
      #if JOURNAL
        destination(w.catalog.label(group.id), selected: w.journalID == group.id && w.scope == .all) {
          entries(in: group.id)
        }
      #else
        destination(w.catalog.label(group.id), selected: w.group == group.id) {
          w.browse(.all, group: group.id)
        }
      #endif
    }
  }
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
