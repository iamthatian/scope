import CloudKit
import Combine
import Observation
import UIKit

#if !HARU_LIST_BENCH
@main
#endif
@MainActor final class PhoneSession: UIResponder, UIApplicationDelegate, ObservableObject {
  let library = AppModel()
  @Published var busy = false
  @Published var problem: String?
  @Published var lastSync: Date?
  private var token: Int32 = 0
  private var dirty: Task<Void, Never>?
  private lazy var cloud = CloudSync(domain: library.kind) { [weak self] message in
    guard let self else { return }
    if let message {
      if problem != message { problem = message }
      reportSyncProblem(message)
    } else {
      if problem != nil { problem = nil }
      reportSyncProblem(nil)
      #if TASKS
        library.refreshFromSync()
      #else
        library.reload()
        library.refresh()
      #endif
    }
  }
  private func reportSyncProblem(_ message: String?) {
    library.feedback.reportSyncProblem(message) { [weak self] in
      guard let self else { return }
      self.library.retry()
      Task { await self.sync() }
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
      library.feedback.post(.statusChanged(.syncing))
      defer { busy = false }
      if await cloud.syncNow() {
        if !(await cloud.hasQuarantine) {
          if problem != nil { problem = nil }
          library.feedback.reportSyncProblem(nil)
          library.feedback.post(.statusChanged(.synced))
        }
        lastSync = Date()
        #if DEBUG
          if let request = try? Storage.Request(library.kind, .libraryStatus),
            let stats = try? Storage.perform(request, as: String.self).dataStatus
          {
            try? Data(stats.utf8).write(
              to: URL.cachesDirectory.appending(path: "haru-sync-status.txt"), options: .atomic)
          }
        #endif
      } else if problem == nil, library.feedback.status == .syncing {
        library.feedback.post(.statusChanged(.idle))
      }
      if let problem, !problem.isEmpty {
        reportSyncProblem(problem)
      }
    #endif
  }
  func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                   options: UIScene.ConnectionOptions) -> UISceneConfiguration {
    let config = UISceneConfiguration(name: "Library", sessionRole: session.role)
    config.delegateClass = PhoneScene.self
    return config
  }
}

@MainActor final class PhoneScene: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  private weak var session: PhoneSession?
  private var observations = Set<AnyCancellable>()
  private var pendingURLs: [URL] = []
  private var cover: UIView?
  private var home: PhoneHome? { window?.rootViewController as? PhoneHome }

  func scene(_ scene: UIScene, willConnectTo connection: UISceneSession, options: UIScene.ConnectionOptions) {
    guard let scene = scene as? UIWindowScene, let delegate = UIApplication.shared.delegate as? PhoneSession else { return }
    let window = UIWindow(windowScene: scene)
    self.window = window
    #if DEBUG
      if Storage.benchmarkRoot != nil {
        window.rootViewController = DeviceBenchmark()
        window.makeKeyAndVisible()
        return
      }
      #if HARU_APP_GROUPS
        if Live.active {
          window.rootViewController = PhoneCloudCheck()
          window.makeKeyAndVisible()
          return
        }
      #endif
    #endif
    session = delegate
    window.tintColor = delegate.library.kind.tint
    pendingURLs = options.urlContexts.map(\.url)
    NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
      .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.applyPreferences() }.store(in: &observations)
    Privacy.shared.$locked.removeDuplicates().sink { [weak self] locked in
      self?.showLibrary(locked: locked)
    }.store(in: &observations)
    applyPreferences()
    window.makeKeyAndVisible()
    Task { await delegate.sync() }
  }

  private func applyPreferences() {
    switch UserDefaults.standard.string(forKey: "HaruAppearance") {
    case "dark": window?.overrideUserInterfaceStyle = .dark
    case "light": window?.overrideUserInterfaceStyle = .light
    default: window?.overrideUserInterfaceStyle = .unspecified
    }
    home?.preferencesChanged()
  }

  private func showLibrary(locked: Bool) {
    guard let session, let window else { return }
    if locked {
      window.endEditing(true)
      window.rootViewController = PhoneUnlock()
    } else {
      let library = PhoneHome(w: session.library, session: session)
      window.rootViewController = library
      library.loadViewIfNeeded()
      pendingURLs.forEach(library.receive)
      pendingURLs.removeAll()
    }
    if let cover { window.bringSubviewToFront(cover) }
  }

  func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    guard session != nil else { return }
    for item in contexts {
      if let home { home.receive(item.url) } else { pendingURLs.append(item.url) }
    }
  }

  func sceneDidBecomeActive(_ scene: UIScene) {
    home?.activate()
    cover?.removeFromSuperview()
    cover = nil
    guard let session else { return }
    Task { await session.sync() }
  }

  func sceneWillResignActive(_ scene: UIScene) {
    home?.resignActive()
    guard session != nil, Privacy.shared.enabled, let window, cover == nil else { return }
    let cover = UIView(frame: window.bounds)
    cover.backgroundColor = .systemBackground
    cover.autoresizingMask = [.flexibleHeight, .flexibleWidth]
    cover.accessibilityViewIsModal = true
    window.addSubview(cover)
    self.cover = cover
  }

  func sceneDidEnterBackground(_ scene: UIScene) {
    guard let session else { return }
    Privacy.shared.lock()
    session.library.retry()
    session.changed()
  }
}

private final class PhoneUnlock: UIViewController {
  private var observations = Set<AnyCancellable>()
  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = 18
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
      stack.widthAnchor.constraint(equalToConstant: 280)
    ])
    let lock = UIImageView(image: UIImage(systemName: "lock.fill", withConfiguration: UIImage.SymbolConfiguration(textStyle: .largeTitle)))
    lock.contentMode = .center
    stack.addArrangedSubview(lock)
    let privacy = Privacy.shared
    #if JOURNAL
      if privacy.verifier != nil {
        let field = UITextField()
        field.borderStyle = .roundedRect
        field.placeholder = String(localized: "Journal passphrase")
        field.isSecureTextEntry = true
        let submit = UIButton(configuration: .tinted(), primaryAction: UIAction(title: String(localized: "Use passphrase")) { [weak field] _ in
          let pass = field?.text ?? ""
          field?.text = nil
          Task { await privacy.check(pass, create: false) }
        })
        field.addAction(UIAction { [weak field, weak submit] _ in
          submit?.isEnabled = !privacy.checking && (field?.text?.count ?? 0) >= 12
        }, for: .editingChanged)
        privacy.$checking.sink { [weak submit, weak field] checking in
          submit?.isEnabled = !checking && (field?.text?.count ?? 0) >= 12
          submit?.configuration?.showsActivityIndicator = checking
        }.store(in: &observations)
        stack.addArrangedSubview(field)
        stack.addArrangedSubview(submit)
      }
    #endif
    stack.addArrangedSubview(UIButton(configuration: .filled(), primaryAction: UIAction(title: String(localized: "Unlock Journal")) { _ in
      Task { await privacy.authenticate() }
    }))
    let error = UILabel()
    error.font = HaruTypography.supporting
    error.textColor = HaruColors.textSecondary
    error.numberOfLines = 0
    stack.addArrangedSubview(error)
    privacy.$message.sink { [weak error] message in
      error?.text = message
      error?.isHidden = message == nil
    }.store(in: &observations)
  }
}

#if DEBUG && HARU_APP_GROUPS
private final class PhoneCloudCheck: UIViewController {
  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    let label = UILabel()
    label.frame = view.bounds.insetBy(dx: 20, dy: 20)
    label.autoresizingMask = [.flexibleHeight, .flexibleWidth]
    label.numberOfLines = 0
    label.text = String(localized: "Checking encrypted iCloud sync…")
    view.addSubview(label)
    Task {
      UIApplication.shared.isIdleTimerDisabled = true
      defer { UIApplication.shared.isIdleTimerDisabled = false }
      label.text = await Live.phone()
    }
  }
}
#endif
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

final class PhoneHome: UITabBarController, UITabBarControllerDelegate {
  enum Destination: Hashable {
    case collection, directory, upcoming, calendar, media, maps, shortcut
  }

  let w: AppModel
  let session: PhoneSession
  private var observations = Set<AnyCancellable>()
  private var workspaces = [Destination: PhoneWorkspace]()
  private var order = [Destination]()
  private var histories = [Destination: [UUID]]()
  private var destinationTab = Destination.collection
  private var pending = false
  private var resumed = false
  private var lastVisit: Int
  private var lastSelected: UUID?
  private var lastSelection = false
  private var lastHealth: AppModel.LibraryHealth = .healthy
  private var headingVisible = false
  private var extending = false
  private var favorite = UserDefaults.standard.string(forKey: "FavoriteDestination") ?? ""
  private(set) var tooltip: TooltipCoordinator?
  private let sheets = PhoneSheets()
  #if TASKS
    private var previousScope = Scope.today
    private var previousProject = ""
    private var previousFilter = SearchFilter()
    private var previousNamedView: String?
    private let calendar = AppleCalendar()
    private var renameTarget: ListRenameTarget?
    private var graphOpen = false
    private var githubPoll: Task<Void, Never>?
  #elseif JOURNAL
    private var searchedFromDay = false
    private var lastQuery = ""
    private var lastDay: Date?
  #endif

  init(w: AppModel, session: PhoneSession) {
    self.w = w
    self.session = session
    lastVisit = w.visitNumber
    lastSelected = w.selected
    super.init(nibName: nil, bundle: nil)
    delegate = self
  }
  required init?(coder: NSCoder) { nil }

  deinit {
    #if TASKS
      githubPoll?.cancel()
    #endif
    NotificationCenter.default.removeObserver(self)
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = HaruColors.surfaceBase
    view.tintColor = w.kind.tint
    registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitPreferredContentSizeCategory.self]) {
      (home: PhoneHome, _) in home.invalidate()
    }
    w.objectWillChange.sink { [weak self] _ in self?.invalidate() }.store(in: &observations)
    session.objectWillChange.sink { [weak self] _ in self?.invalidate() }.store(in: &observations)
    let notifications = NotificationCenter.default
    notifications.publisher(for: OpenCaptureIntent.opened).receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.consumeCapture() }.store(in: &observations)
    notifications.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.automaticBackup() }.store(in: &observations)
    #if TASKS
      w.composer.objectWillChange.sink { [weak self] _ in self?.invalidate() }.store(in: &observations)
      if favorite == "Focus" { setFavorite("") }
      WatchCompanion.shared.start(w)
    #endif
    consumeCapture()
    render()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard let window = view.window else { return }
    NotificationCenter.default.removeObserver(self, name: UIWindow.didBecomeKeyNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(becameKey),
      name: UIWindow.didBecomeKeyNotification, object: window)
    becameKey()
    if tooltip == nil {
      tooltip = installHaruTooltips(in: window)
      installHaruFeedback(w.feedback, in: window) { [weak self] in self?.w.selecting == true ? 64 : 8 }
    }
    preferencesChanged()
    resume()
    automaticBackup()
    invalidate()
  }

  @objc private func becameKey() {
    if viewIfLoaded?.window?.isKeyWindow == true { w.presentationController = self }
  }

  private var placeKey: String {
    #if TASKS
      w.viewPlaceKey
    #else
      w.viewKey
    #endif
  }
  private var storageKey: String? {
    viewIfLoaded?.window?.windowScene.map { "HaruLibraryPlaces.v1." + $0.session.persistentIdentifier }
  }

  func resignActive() {
    if w.ready, let storageKey { UserDefaults.standard.set(w.scenePlaces(placeKey), forKey: storageKey) }
    #if TASKS
      githubPoll?.cancel()
      githubPoll = nil
    #endif
  }

  func activate() {
    automaticBackup()
    preferencesChanged()
    consumeCapture()
  }

  private func resume() {
    guard !resumed, w.ready, let storageKey else { return }
    resumed = true
    w.resumePlaces(UserDefaults.standard.data(forKey: storageKey), key: placeKey, rows: w.visible)
    #if TASKS
      if w.scope == .all && w.group.isEmpty && w.selected == nil && !w.filter.hasCriteria && w.namedView == nil {
        w.browse(.today)
      }
    #elseif JOURNAL
      guard path.isEmpty else { return }
      destinationTab = journalTab
      w.history = true
      w.focusBody = nil
      w.selected = nil
    #endif
  }

  func preferencesChanged() {
    let next = UserDefaults.standard.string(forKey: "FavoriteDestination") ?? ""
    if next != favorite {
      favorite = next
      workspaces[.shortcut] = nil
      invalidate()
    }
    #if TASKS
      let poll = viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive &&
        UserDefaults.standard.bool(forKey: "haru.tasks.github.poll")
      if poll && githubPoll == nil {
        githubPoll = Task { [weak w] in
          while !Task.isCancelled {
            guard let w else { return }
            await w.githubWatcher.refresh(w)
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
          }
        }
      } else if !poll {
        githubPoll?.cancel()
        githubPoll = nil
      }
    #endif
  }

  private func setFavorite(_ id: String) {
    UserDefaults.standard.set(id, forKey: "FavoriteDestination")
    preferencesChanged()
  }

  private func consumeCapture() {
    guard !Privacy.shared.locked, UserDefaults.standard.bool(forKey: OpenCaptureIntent.flag) else { return }
    UserDefaults.standard.removeObject(forKey: OpenCaptureIntent.flag)
    w.exchanging = true
  }

  private func automaticBackup() {
    guard viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive, w.ready,
      !w.recoveryOnly, !w.restoredCopy, !w.hasDrafts else { return }
    w.backups.automatic()
  }

  private func notifyIfNeeded() {
    let library = w
    guard library.ready else { return }
    let health = library.libraryHealth
    guard health != lastHealth else { return }
    lastHealth = health
    switch health {
    case .healthy:
      break
    case .isolatedItems(let count):
      let noun = count == 1 ? "document needs" : "documents need"
      library.feedback.warning(
        "\(count) \(noun) attention",
        description: "The rest of your library is available. Review in Settings → Data → Library Recovery.",
        action: FeedbackAction(id: "recovery.review", title: "Review…") { [weak library] in
          library?.openRecovery()
        },
        lifetime: .undoable,
        dedupeKey: "recovery.isolated.\(count)"
      )
    case .readOnlyUpgrade:
      library.feedback.warning(
        "Library is temporarily read-only",
        description: "Haru couldn’t complete the library update. Review recovery options to continue.",
        action: FeedbackAction(id: "recovery.review", title: "Review…") { [weak library] in
          library?.openRecovery()
        },
        lifetime: .persistent,
        dedupeKey: "recovery.readonly"
      )
    case .restoredCopy:
      library.feedback.info(
        "Viewing restored local backup",
        description: "Your original library is unchanged. Switch back in Library Recovery.",
        action: FeedbackAction(id: "recovery.review", title: "Options…") { [weak library] in
          library?.openRecovery()
        },
        dedupeKey: "recovery.restored"
      )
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

  private var path: [UUID] {
    get { histories[.collection] ?? [] }
    set { setPath(newValue, for: .collection) }
  }

  private func routeKey(_ destination: Destination) -> Destination {
    destination == .upcoming ? .collection : destination
  }

  private func setPath(_ value: [UUID], for destination: Destination) {
    let key = routeKey(destination)
    guard histories[key, default: []] != value else { return }
    histories[key] = value
    if key == .collection {
      if !value.isEmpty { destinationTab = activeList }
      w.selected = value.last
      w.showingDetail = !value.isEmpty
      #if JOURNAL
        if value.isEmpty && !w.history && w.scope == .all {
          w.history = true
          w.focusBody = nil
        }
      #endif
    } else if destinationTab == key { w.showingDetail = !value.isEmpty }
    invalidate()
  }

  func receive(_ url: URL) {
    resumed = true
    if url.host == "capture", url.scheme == w.kind.scheme {
      w.exchanging = true
      return
    }
    #if TASKS
      if url.host == "habits", url.scheme == w.kind.scheme { destinationTab = .collection; path = [] }
    #endif
    w.receive(url)
    #if JOURNAL
      if let id = w.selected {
        destinationTab = .collection
        path = [id]
        w.reviewTarget = nil
      }
    #else
      if let id = w.selected, id != path.last { path.append(id) }
    #endif
    invalidate()
  }

  func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
    guard let next = order.first(where: { workspaces[$0] === viewController }) else { return }
    #if TASKS
      if next != destinationTab { w.selectedHabitID = nil }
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
    destinationTab = next
    w.showingDetail = !(histories[routeKey(destinationTab)] ?? []).isEmpty
    invalidate()
  }

  func invalidate() {
    guard !pending else { return }
    pending = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      pending = false
      render()
    }
  }

  private func render() {
    resume()
    notifyIfNeeded()
    if lastSelection != w.selecting { lastSelection = w.selecting; extending = false }
    if lastVisit != w.visitNumber {
      lastVisit = w.visitNumber
      let restored = w.returningToList ? [] : (w.selected.map { [$0] } ?? [])
      #if JOURNAL
        destinationTab = journalTab
      #else
        destinationTab = activeList
      #endif
      setPath(restored, for: destinationTab)
    }
    #if TASKS
      if let id = w.notificationTarget { path = [id]; w.notificationTarget = nil }
      if graphOpen != (w.graphFocus != nil) {
        graphOpen = w.graphFocus != nil
        if graphOpen { path = [] }
      }
      if lastSelected != w.selected, let id = w.selected, !w.returningToList, id != path.last {
        destinationTab = activeList
        path = [id]
      }
    #elseif NOTES
      if lastSelected != w.selected, let id = w.selected, !w.returningToList, !path.isEmpty, id != path.last {
        if let index = path.lastIndex(of: id) { path = Array(path.prefix(index + 1)) }
        else { path.append(id) }
      }
    #else
      if lastQuery != w.query {
        if lastQuery.isEmpty && !w.query.isEmpty { searchedFromDay = !w.history; w.history = true }
        if w.query.isEmpty && searchedFromDay { w.history = false; searchedFromDay = false }
        lastQuery = w.query
      }
      if lastDay != w.day {
        lastDay = w.day
        if path.isEmpty && !w.history, let id = w.selected, w.item(id)?.revision == 0 { path = [id] }
      }
      if let id = w.reviewTarget {
        setPath([id], for: [.calendar, .media, .maps].contains(destinationTab) ? destinationTab : .collection)
        w.reviewTarget = nil
      }
    #endif
    lastSelected = w.selected
    var tabs: [(Destination, String, String)]
    #if TASKS
      let label = w.scope == .today || w.scope == .upcoming ? String(localized: "Today") : String(localized: "Tasks")
      tabs = [(.collection, label, "checkmark.circle"),
              (.upcoming, String(localized: "Upcoming"), "calendar.badge.clock"),
              (.calendar, String(localized: "Calendar"), "calendar"),
              (.directory, String(localized: "Browse"), "square.grid.2x2")]
    #elseif NOTES
      tabs = [(.directory, String(localized: "Library"), "books.vertical"),
              (.collection, String(localized: "Notes"), "note.text")]
    #else
      tabs = [(.collection, String(localized: "Timeline"), "list.bullet.rectangle"),
              (.calendar, String(localized: "Calendar"), "calendar"),
              (.media, String(localized: "Media"), "photo.on.rectangle"),
              (.maps, String(localized: "Maps"), "map"),
              (.directory, String(localized: "Journals"), "books.vertical")]
    #endif
    if !favorite.isEmpty && (favoriteGroup != nil || ["Matrix", "Pinned", "Favorites"].contains(favorite)) {
      tabs.append((.shortcut, extraLabel, "star"))
    }
    let ids = tabs.map { $0.0 }
    let controllers = tabs.map { id, title, icon in
      let workspace = workspaces[id] ?? makeWorkspace(id)
      workspaces[id] = workspace
      if workspace.tabBarItem.title != title {
        workspace.tabBarItem = UITabBarItem(title: title, image: UIImage(systemName: icon), tag: 0)
      }
      return workspace
    }
    if order != ids || viewControllers != controllers {
      order = ids
      workspaces = workspaces.filter { ids.contains($0.key) }
      setViewControllers(controllers, animated: false)
      customizableViewControllers = []
    }
    if !order.contains(destinationTab) { destinationTab = order[0] }
    guard let current = workspaces[destinationTab] else { return }
    if selectedViewController !== current { selectedViewController = current }
    if let page = current.collection as? PhoneCollection { update(page) }
    if let page = current.collection as? PhoneDirectory { update(page, shortcuts: destinationTab == .shortcut) }
    var routes = (histories[routeKey(destinationTab)] ?? []).map(PhoneWorkspace.Route.record)
    #if TASKS
      if let habit = w.selectedHabitID, [.collection, .upcoming, .calendar].contains(destinationTab) {
        routes.append(.habit(habit))
      }
      if destinationTab == .shortcut && favorite == "Matrix" { current.collection.navigationItem.title = "Matrix · " + heading }
    #endif
    current.display(routes)
    let hide = traitCollection.horizontalSizeClass != .regular && !routes.isEmpty
    if #available(iOS 18, *) {
      if isTabBarHidden != hide { setTabBarHidden(hide, animated: view.window != nil && !UIAccessibility.isReduceMotionEnabled) }
    } else { tabBar.isHidden = hide }
    if view.window != nil { presentSheets() }
  }

  private func makeWorkspace(_ id: Destination) -> PhoneWorkspace {
    let root: UIViewController
    switch id {
    case .collection, .upcoming: root = PhoneCollection()
    case .shortcut:
      #if TASKS
        if favorite == "Matrix" {
          root = PriorityMatrix(w: w) { [weak self] row in self?.path = [row.id] }
        } else { root = PhoneDirectory(style: .plain) }
      #else
        root = PhoneDirectory(style: .plain)
      #endif
    #if TASKS
      case .calendar: root = CalendarPanel(w: w, calendar: calendar)
    #elseif JOURNAL
      case .calendar, .maps, .media:
        let open: (Row) -> Void = { [weak self] entry in
          self?.w.selectEntry(entry)
          self?.setPath([entry.id], for: id)
        }
        if id == .calendar {
          root = JournalCalendar(w: w, open: open) { [weak self] day in
            self?.w.create(on: day)
            if let entry = self?.w.selected { self?.setPath([entry], for: id) }
          }
          root.title = String(localized: "Calendar")
        } else if id == .media {
          root = JournalMedia(w: w, open: open)
          root.title = String(localized: "Media")
        } else {
          root = JournalMaps(w: w, open: open)
          root.title = String(localized: "Maps")
        }
    #endif
    default: root = PhoneDirectory(style: .insetGrouped)
    }
    let key = routeKey(id)
    return PhoneWorkspace(collection: root, makePage: { [weak self, w] route in
      switch route {
      case .record(let uuid):
        return PhoneDetail(w: w, id: uuid, closePane: { [weak self] in
          guard let self, let history = histories[key], history.last == uuid else { return }
          setPath(Array(history.dropLast()), for: key)
        }, open: { [weak self] destination in
          guard let self else { return }
          let prefix = key == .collection ? [] : histories[key, default: []]
          setPath(prefix + [destination], for: key)
        })
      #if TASKS
        case .habit:
          guard let habit = w.selectedHabit else { return UIViewController() }
          let page = HabitPhonePage(w: w, record: habit)
          page.navigationItem.leftBarButtonItem = .phone("Back", "chevron.backward") { w.selectedHabitID = nil }
          return page
      #endif
      }
    }, didPop: { [weak self] depth in
      guard let self, destinationTab == id else { return }
      #if TASKS
        w.selectedHabitID = nil
      #endif
      setPath(Array(histories[key, default: []].prefix(depth)), for: key)
    })
  }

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

  var itemList: PhoneListViewport {
    typealias Item = PhoneListViewport.Item
    var top: [Item] = []
    var rows: [Item] = []
    var tail: [Item] = []
    var gallery = false
    if showHeading { top.append(Item(.heading(heading))) }
    #if !TASKS
      if w.filter.advanced || w.tagFilter != nil || w.filter.rule != nil || w.filter.grouping != nil
        || w.filter.sort != nil
      {
        let labels = w.activeFilterLabels
        if !labels.isEmpty { top.append(Item(.filters(labels.joined(separator: " · ")))) }
      }
    #else
      if let list = w.currentProject, renameTarget == .title(list.id) {
        top.append(Item(.rename(list) { [weak self] in
          guard let self, renameTarget == .title(list.id) else { return }
          renameTarget = nil
          invalidate()
        }))
      }
      if let project = w.currentProject, w.scope != .trash && !w.isHistory {
        top.append(Item(.project(project) { [weak self] action in self?.projectAction(action, list: project) }))
      }
    #endif
    #if TASKS
      let habits = w.listHabitRows
      let noHabits = habits.isEmpty
    #else
      let noHabits = true
    #endif
    if noHabits && w.visible.isEmpty && !w.hasMoreSearch && !w.searchLoading {
      top.append(Item(.empty(emptyTitle, symbol, canClearFilters)))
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
      refresh: { [session] in await session.sync() },
      open: { [weak self] id in
        guard let self else { return }
        if !w.selecting { path = [id] }
        else if extending {
          w.selectRange(to: id, in: w.visible)
          extending = false
        } else { w.toggleSelection(id, in: w.visible) }
      },
      headingVisibility: { [weak self] visible in
        guard let self else { return }
        if headingVisible != visible { headingVisible = visible; invalidate() }
      })
  }
  var heading: String {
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

  private var favoriteGroup: CollectionRecord? {
    w.catalog.groups(w.kind.primary).first { $0.id == favorite }
  }
  private var extraLabel: String { favoriteGroup?.name ?? favorite }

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

  private func update(_ page: PhoneCollection) {
    page.disappeared = { [weak self] in
      guard let self, headingVisible else { return }
      headingVisible = false
      invalidate()
    }
    toolbar(page.navigationItem)
    page.updateSelection(w)
    #if TASKS
      page.updateTop(w)
      let open: (Row) -> Void = { [weak self] in self?.path = [$0.id] }
      if w.scope == .habits {
        page.display("habits") { HabitTracker(w: w, count: 3) }
      } else if w.layout == .overview, let project = w.currentProject, !w.selecting && w.scope != .trash {
        page.display("overview." + project.id, inset: 16) { ProjectOverviewCanvas(w: w, project: project) }
      } else if w.scope == .habitHistory {
        page.display("habitHistory") { HabitHistory(w: w) }
      } else if w.scope == .sessionHistory {
        page.display("sessionHistory") { SessionHistory(w: w) }
      } else if let mode = w.layout.reviewMode, (!w.selecting || mode == .timeline) && w.scope != .trash && !w.isHistory {
        let key = w.viewKey + "." + w.layout.rawValue
        switch w.layout {
        case .board: page.display(key) { TaskBoard(w: w, open: open, embedded: true) }
        case .matrix: page.display(key) { PriorityMatrix(w: w, open: open) }
        default: page.display(key, inset: 16) { TaskReview(w: w, mode: mode, embeddedOpen: open) }
        }
      } else { page.displayList(itemList, tooltip: tooltip) }
    #else
      page.displayList(itemList, tooltip: tooltip)
    #endif
    page.navigationItem.title = showsInlineHeading ? "" : heading
  }

  private func create() {
    #if TASKS
      w.openComposer()
    #else
      guard w.scope == .all && !w.selecting else { return }
      w.query = ""
      #if JOURNAL
        w.create(today: w.history)
      #else
        w.create()
      #endif
      if let id = w.selected { path = [id] }
    #endif
  }

  private func toolbar(_ bar: UINavigationItem) {
    let w = self.w
    var leading = [UIBarButtonItem]()
    var trailing = [UIBarButtonItem]()
    #if TASKS
      if !w.showingOverview && !w.isHistory && !w.isHabitScope && w.scope != .trash {
        let filter = UIButton(type: .system)
        filter.setImage(UIImage(systemName: "line.3.horizontal.decrease.circle"), for: .normal)
        filter.accessibilityLabel = String(localized: "Filters")
        let conditions = w.filterConditions
        filter.accessibilityValue = conditions.map(\.label).joined(separator: " · ")
        filter.setTitle(conditions.isEmpty ? nil : " " + String(conditions.count), for: .normal)
        filter.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        filter.tintColor = conditions.isEmpty ? .secondaryLabel : w.kind.tint
        filter.backgroundColor = w.kind.tint.withAlphaComponent(conditions.isEmpty ? 0 : 0.1)
        filter.layer.cornerRadius = 7
        filter.frame.size = CGSize(width: 46, height: 28)
        filter.addAction(UIAction { [weak self, weak filter] _ in
          self?.popover(TaskFilterPopover(w: w) { [weak self] in self?.dismiss(animated: true) }, from: filter)
        }, for: .touchUpInside)
        leading.append(UIBarButtonItem(customView: filter))
        let display = UIButton(type: .system)
        display.setImage(UIImage(systemName: "slider.horizontal.3"), for: .normal)
        display.accessibilityLabel = String(localized: "Display")
        display.frame.size = CGSize(width: 40, height: 28)
        display.addAction(UIAction { [weak self, weak display] _ in
          self?.popover(TaskDisplayPopover(w: w), from: display)
        }, for: .touchUpInside)
        leading.append(UIBarButtonItem(customView: display))
      }
      if w.hasActiveFocus { trailing.append(.phone("Manage focus session", "timer") { w.requestFocus() }) }
      if !w.selecting { trailing.append(.phone(String(localized: "Review"), "chart.bar") { w.show(.review) }) }
    #else
      let active = w.filter.advanced || w.tagFilter != nil
      let filters = UIButton(type: .system)
      filters.setImage(UIImage(systemName: "line.3.horizontal.decrease.circle" + (active ? ".fill" : "")), for: .normal)
      filters.accessibilityLabel = String(localized: "Search filters")
      filters.frame.size = CGSize(width: 40, height: 28)
      filters.addAction(UIAction { [weak self, weak filters] _ in
        self?.popover(SearchActions(w: w) { [weak self] in self?.dismiss(animated: true) }, from: filters)
      }, for: .touchUpInside)
      leading.append(UIBarButtonItem(customView: filters))
    #endif
    if w.selecting {
      trailing.append(UIBarButtonItem(systemItem: .done, primaryAction: UIAction { _ in w.endSelection() }))
    } else {
      trailing.append(.phone(String(localized: "Search"), "magnifyingglass") { w.openPalette(.search) })
    }
    let more = UIBarButtonItem(image: UIImage(systemName: session.busy ? "icloud.and.arrow.down" : "ellipsis.circle"), menu: libraryMenu())
    more.accessibilityLabel = String(localized: "More actions")
    trailing.append(more)
    #if NOTES
      trailing.append(UIBarButtonItem(customView: NoteViewMenu(w: w)))
    #endif
    #if TASKS
      if !w.selecting {
        trailing.append(.phone(w.scope == .habits ? String(localized: "New habit") : String(localized: "New task"), "plus") { w.openComposer() })
      }
    #else
      if w.scope == .all && !w.selecting {
        trailing.append(.phone("New " + w.kind.singular, "square.and.pencil") { [weak self] in self?.create() })
      }
    #endif
    bar.leftBarButtonItems = leading
    bar.rightBarButtonItems = trailing.reversed()
  }

  private func popover(_ page: UIViewController, from source: UIView? = nil) {
    page.modalPresentationStyle = .popover
    if let popover = page.popoverPresentationController {
      popover.sourceView = source ?? view
      popover.sourceRect = source?.bounds ?? CGRect(x: 44, y: view.safeAreaInsets.top + 40, width: 1, height: 1)
    }
    present(page, animated: !UIAccessibility.isReduceMotionEnabled)
  }

  private func libraryMenu() -> UIMenu {
    let w = self.w
    var actions: [UIMenuElement] = [
      phoneAction(String(localized: "Commands"), "command") { w.openPalette(.command) },
      phoneAction(String(localized: "Search"), "magnifyingglass") { w.openPalette(.search) }
    ]
    if w.scope != .trash && !w.selecting {
      actions.append(phoneAction(String(localized: "Select"), "checkmark.circle") { w.selecting = true })
    }
    actions.append(UIMenu(title: String(localized: "Navigate"), children: phoneNavigation(w) { [weak self] in self?.path = [$0] }))
    actions.append(phoneAction(String(localized: "Sync Now"), "arrow.triangle.2.circlepath", enabled: !session.busy) { [session] in
      Task { await session.sync() }
    })
    if let last = session.lastSync {
      actions.append(phoneAction("Synced " + last.formatted(date: .omitted, time: .standard), enabled: false) {})
    }
    var tools: [UIMenuElement] = [
      phoneAction(String(localized: "Quick capture…"), "square.and.pencil") { w.exchanging = true },
      phoneAction(String(localized: "Import and export…"), "arrow.up.arrow.down") { w.transferring = true }
    ]
    if w.kind != .journal {
      tools.append(phoneAction(String(localized: "Browse attachments…"), "paperclip") { w.filesVisible = true })
    }
    tools.append(UIMenu(title: String(localized: "Manage"), children: [
      phoneAction(w.kind.primary.label + "s…") { w.managing = w.kind.primary },
      phoneAction(w.kind.tagPluralTitle + "…") { w.managing = .tag },
      phoneAction(String(localized: "Templates…")) { w.managing = .template }
    ]))
    actions.append(UIMenu(title: String(localized: "Library tools"), children: tools))
    actions.append(phoneAction(String(localized: "Settings"), "gearshape") { w.preferences = true })
    #if JOURNAL
      if !Calendar.current.isDateInToday(w.displayedDay) && w.scope != .trash {
        actions.append(phoneAction(String(localized: "New entry today"), "square.and.pencil") { [weak self] in
          w.create(today: true)
          if let id = w.selected { self?.path = [id] }
        })
      }
      if Privacy.shared.enabled { actions.append(phoneAction(String(localized: "Lock Journal"), "lock") { Privacy.shared.lock() }) }
    #endif
    return UIMenu(children: actions)
  }

  override var keyCommands: [UIKeyCommand]? {
    let commands: [(String, UIKeyModifierFlags)] = [
      ("[", .command), ("]", .command), ("k", .command), ("f", [.command, .shift]),
      ("n", .command), ("n", [.command, .shift]), ("z", [.command, .alternate]), ("z", [.command, .alternate, .shift]),
      (UIKeyCommand.inputUpArrow, [.command, .alternate]), (UIKeyCommand.inputDownArrow, [.command, .alternate])
    ]
    return commands.map { UIKeyCommand(input: $0.0, modifierFlags: $0.1, action: #selector(command(_:))) }
  }

  @objc private func command(_ command: UIKeyCommand) {
    let shift = command.modifierFlags.contains(.shift)
    switch command.input {
    case "[", "]": w.travel(back: command.input == "[", in: w.visible)
    case "k": w.openPalette(.command)
    case "f": w.openPalette(.search)
    case "n": if shift { w.exchanging = true } else { create() }
    case "z": if !w.hasDrafts { w.reverseChange(redo: shift) }
    default:
      w.step(command.input == UIKeyCommand.inputUpArrow ? -1 : 1, in: w.visible)
      if let id = w.selected { path = [id] }
    }
  }

  #if TASKS
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      if path.isEmpty, w.paletteMode == nil, !w.composer.isPresented,
         let key = presses.first?.key, w.handleKey(key) { return }
      super.pressesBegan(presses, with: event)
    }

    private func newList(parent: String?) {
      present(NewListSheet(w: w, initialParentID: parent) { [weak self] created in
        guard let self else { return }
        path = []
        w.tagFilter = nil
        w.browse(.all, group: created.id)
        destinationTab = activeList
        invalidate()
      }, animated: true)
    }

    private func projectAction(_ action: PhoneListHeader.ProjectAction, list: CollectionRecord, sidebar: Bool = false) {
      switch action {
      case .rename:
        renameTarget = sidebar ? .sidebar(list.id) : .title(list.id)
        invalidate()
      case .newTask:
        w.browse(.all, group: list.id)
        w.openComposer()
      case .sublist: newList(parent: list.id)
      case .appearance: present(ListAppearanceSheet(w: w, list: list), animated: true)
      case .move: present(MoveListSheet(w: w, list: list), animated: true)
      case .settings: w.listSettingsTarget = list
      case .delete:
        if !w.catalog.listChildren(of: list.id).isEmpty {
          present(ListSubtreeDispositionSheet(w: w, list: list), animated: true)
        } else { _ = w.deleteProject(list) }
      }
    }
  #endif

  #if NOTES
    private var editingFolder: String?
    private func confirmDelete(_ folder: CollectionRecord) {
      let alert = UIAlertController(title: "Delete “\(folder.name)”?",
        message: String(localized: "Notes inside this folder will remain in All Notes."), preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: String(localized: "Delete Folder"), style: .destructive) { [w] _ in _ = w.deleteFolder(folder) })
      alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
      present(alert, animated: true)
    }
  #endif

  private func update(_ page: PhoneDirectory, shortcuts: Bool) {
    typealias Entry = PhoneDirectory.Entry
    typealias Section = PhoneDirectory.Section
    let w = self.w
    func item(_ name: String, _ icon: String, _ action: @escaping () -> Void) -> Entry {
      Entry(.init(title: name, icon: icon, tint: w.kind.tint, selected: false, open: action))
    }
    func destination(_ name: String, _ icon: String, _ selected: Bool, _ action: @escaping () -> Void) -> Entry {
      Entry(.init(title: name, icon: icon, tint: w.kind.tint, selected: selected) { [weak self] in
        guard let self else { return }
        path = []
        action()
        #if JOURNAL
          for key in [Destination.calendar, .media, .maps] { setPath([], for: key) }
          destinationTab = journalTab
        #else
          destinationTab = activeList
        #endif
        invalidate()
      })
    }

    if shortcuts {
      page.title = extraLabel
      let rows = shortcutItems.map { row in
        var entry = item(row.name, symbol) { [weak self] in
          #if NOTES
            w.reveal(row)
          #elseif JOURNAL
            w.journalID = row.collectionID
            w.jump(row.date)
          #else
            w.jump(row)
          #endif
          self?.path = [row.id]
          self?.destinationTab = self?.activeList ?? .collection
          self?.invalidate()
        }
        entry.record = row
        return entry
      }
      page.apply([Section(title: "", entries: rows)], library: w, tooltip: tooltip)
      var empty = UIContentUnavailableConfiguration.empty()
      empty.text = String(localized: "No items")
      empty.image = UIImage(systemName: "star")
      page.contentUnavailableConfiguration = rows.isEmpty ? empty : nil
      return
    }
    page.title = w.kind == .tasks ? String(localized: "Browse") : w.kind == .notes ? String(localized: "Library") : String(localized: "Journals")
    var main = Section(title: w.kind.rawValue)
    #if TASKS
      for scope in [Scope.inbox, .today, .upcoming, .all, .habits] {
        main.entries.append(destination(scope.label, destinationIcon(scope), w.namedView == nil && w.group.isEmpty && w.scope == scope) {
          w.browse(scope)
        })
      }
    #elseif NOTES
      main.entries = [
        destination(String(localized: "All Notes"), "note.text", w.scope == .all && w.group.isEmpty && w.filter == SearchFilter()) { w.browse() },
        destination(String(localized: "Pinned"), "pin", w.namedView == "pinned") { w.openNamedView("pinned", criteria: SearchFilter(starred: true)) },
        destination(String(localized: "Trash"), "trash", w.scope == .trash) { w.browse(.trash) }
      ]
    #else
      main.entries = [destination(String(localized: "All Journals"), "books.vertical", w.scope == .all && w.journalID == nil && w.namedView == nil) {
        w.selectJournal(nil)
      }]
    #endif
    var sections = [main]
    #if !TASKS
      let saved = w.catalog.groups(.search)
      if !saved.isEmpty {
        sections.append(Section(title: String(localized: "Saved views"), entries: saved.map { record in
          destination(record.name, "star", w.namedView == "search." + record.id) {
            if let filter = record.filter { w.openNamedView("search." + record.id, criteria: filter) }
          }
        }))
      }
      let tags = w.catalog.groups(.tag)
      if !tags.isEmpty {
        sections.append(Section(title: String(localized: "Tags"), entries: tags.map { tag in
          destination(tag.name, "number", w.namedView == "tag." + tag.id) {
            w.openNamedView("tag." + tag.id, criteria: SearchFilter(tag: tag.id))
          }
        }))
      }
    #endif
    #if NOTES
      func editor(_ group: CollectionRecord?) -> Entry {
        var result = item("", "folder") {}
        result.draft = group?.name ?? ""
        result.placeholder = String(localized: "Folder name")
        result.commit = { [weak self] draft in
          guard let self else { return }
          editingFolder = nil
          invalidate()
          guard let name = draft?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return }
          if let group { _ = w.renameFolder(group, to: name) }
          else if let created = w.createFolder(named: name) {
            path = []
            w.tagFilter = nil
            w.browse(.all, group: created.id)
            destinationTab = activeList
          }
        }
        return result
      }
      var folders = Section(title: String(localized: "Folders"), add: phoneAction(String(localized: "New folder"), "plus") { [weak self] in
        self?.editingFolder = ""
        self?.invalidate()
      })
      if editingFolder == "" { folders.entries.append(editor(nil)) }
      for group in w.folderRecords {
        if editingFolder == group.id { folders.entries.append(editor(group)); continue }
        var row = destination(w.catalog.label(group.id), "folder", w.group == group.id) { w.browse(.all, group: group.id) }
        let rename: () -> Void = { [weak self] in self?.editingFolder = group.id; self?.invalidate() }
        let remove: () -> Void = { [weak self] in self?.confirmDelete(group) }
        row.menu = UIMenu(children: [
          phoneAction(String(localized: "Rename"), "pencil", perform: rename),
          phoneAction(String(localized: "Delete Folder"), "trash", destructive: true, perform: remove)
        ])
        let edit = UIContextualAction(style: .normal, title: String(localized: "Rename")) { _, _, done in done(true); rename() }
        edit.image = UIImage(systemName: "pencil")
        edit.backgroundColor = HaruColors.statusWaiting
        let delete = UIContextualAction(style: .destructive, title: String(localized: "Delete")) { _, _, done in done(true); remove() }
        delete.image = UIImage(systemName: "trash")
        row.swipes = [delete, edit]
        folders.entries.append(row)
      }
      sections.append(folders)
    #elseif JOURNAL
      if w.scope != .trash {
        sections.append(Section(title: String(localized: "Display options"), entries: [
          item(String(localized: "Use as Default for Journals"), "checkmark") { w.useViewAsDefault() },
          item(String(localized: "Reset View to Default"), "arrow.counterclockwise") { [weak self] in
            w.resetView()
            self?.destinationTab = self?.journalTab ?? .collection
            self?.invalidate()
          }
        ]))
      }
      let journals = w.catalog.groups(.journal)
      if !journals.isEmpty {
        sections.append(Section(title: String(localized: "Journals"), entries: journals.map { group in
          destination(w.catalog.label(group.id), "folder", w.journalID == group.id && w.scope == .all) { w.selectJournal(group.id) }
        }))
      }
    #else
      var lists = Section(title: String(localized: "Lists"), add: phoneAction(String(localized: "New list"), "plus") { [weak self] in
        self?.newList(parent: nil)
      })
      for entry in PhoneListEntry.visible(in: w) {
        let list = entry.list
        let editing = renameTarget == .sidebar(list.id)
        let action: (PhoneListHeader.ProjectAction) -> Void = { [weak self] in self?.projectAction($0, list: list, sidebar: true) }
        var row = Entry(.init(title: list.name, icon: list.listIconName, tint: list.listTintColor, selected: w.group == list.id,
          expanded: entry.expanded, toggle: entry.hasChildren ? { w.toggleListExpanded(list.id) } : nil,
          editIcon: { action(.appearance) }, editing: editing) { [weak self] in
            self?.path = []
            w.tagFilter = nil
            w.browse(.all, group: list.id)
            self?.destinationTab = self?.activeList ?? .collection
            self?.invalidate()
          })
        row.depth = entry.depth
        row.menu = PhoneProjectCell.menu(w, list: list, perform: action)
        if editing {
          row.draft = list.name
          row.placeholder = String(localized: "List name")
          row.commit = { [weak self] (draft: String?) in
            self?.renameTarget = nil
            self?.invalidate()
            if let draft, draft != list.name, let current = w.catalog.activeGroup(list.id) { w.renameProject(current, to: draft) }
          }
        }
        lists.entries.append(row)
      }
      sections.append(lists)
      sections.append(Section(title: "", entries: [
        destination(String(localized: "History"), "book.closed", w.isHistory) { w.browse(.done) },
        destination(String(localized: "Trash"), "trash", w.scope == .trash) { w.browse(.trash) }
      ]))
    #endif
    #if !JOURNAL
      sections.append(Section(title: String(localized: "Tab bar"), entries: [
        item(String(localized: "Extra tab") + "    " + (extraLabel.isEmpty ? String(localized: "None") : extraLabel), "star") { [weak self] in
          guard let self else { return }
          var options = [("", String(localized: "None"))]
          #if TASKS
            options.append(("Matrix", String(localized: "Matrix")))
          #else
            options.append(("Pinned", String(localized: "Pinned")))
          #endif
          options += w.catalog.groups(w.kind.primary).map { ($0.id, w.catalog.label($0.id)) }
          let picker = PhoneTabPicker(options, selected: favorite) { [weak self] in self?.setFavorite($0) }
          present(UINavigationController(rootViewController: picker), animated: true)
        }
      ]))
    #endif
    var tools = Section(title: String(localized: "Library"))
    if w.kind != .journal { tools.entries.append(item(String(localized: "Attachments"), "paperclip") { w.filesVisible = true }) }
    #if !NOTES
      tools.entries.append(item("Manage " + w.kind.primary.label.lowercased() + "s", "folder.badge.plus") { w.managing = w.kind.primary })
    #endif
    tools.entries.append(item(w.kind.tagPluralTitle, "number") { w.managing = .tag })
    tools.entries.append(item(String(localized: "Templates"), "doc.on.doc") { w.managing = .template })
    sections.append(tools)
    var settings = Section(title: "")
    settings.entries.append(item(String(localized: "Import and export"), "arrow.up.arrow.down") { w.transferring = true })
    #if TASKS
      settings.entries.append(item(String(localized: "Import TickTick"), "tray.and.arrow.down") { w.show(.migrate) })
    #endif
    settings.entries.append(item(String(localized: "Settings"), "gearshape") { w.preferences = true })
    sections.append(settings)
    page.apply(sections, library: w, tooltip: tooltip)
  }

  private func presentSheets() {
    let w = self.w
    let open: (Row) -> Void = { [weak self] row in self?.path = [row.id] }
    sheets.begin()
    defer { sheets.finish() }
    if let mode = w.paletteMode {
      sheets.show("palette", from: self, clear: { w.paletteMode = nil }) {
        let visit: (UUID) -> Void = { [weak self] id in
          guard let self else { return }
          destinationTab = activeList
          path = [id]
          invalidate()
        }
        #if TASKS
          let commands = TasksCommandProvider(w: w, onOpenTask: visit, onFocusCapture: { w.openComposer() })
          let search = TasksSearchProvider(w: w, onOpenTask: visit)
        #elseif NOTES
          let commands = NotesCommandProvider(w: w, onOpenNote: visit)
          let search = NotesSearchProvider(w: w, onOpenNote: visit)
        #else
          let select: (JournalViewMode) -> Void = { [weak self] mode in
            switch mode {
            case .timeline: self?.destinationTab = .collection
            case .calendar: self?.destinationTab = .calendar
            case .maps: self?.destinationTab = .maps
            case .media: self?.destinationTab = .media
            }
            self?.invalidate()
          }
          let commands = JournalCommandProvider(w: w, onOpenEntry: visit, onSelectMode: select)
          let search = JournalSearchProvider(w: w, onOpenEntry: visit, onSelectMode: select)
        #endif
        return PaletteView(mode: mode, commandProvider: commands, searchProvider: search, close: { w.paletteMode = nil })
      }
    }
    if w.preferences {
      sheets.show("settings", from: self, clear: { w.preferences = false }) {
        let page = LibrarySettings(library: w, syncStatus: PhoneSyncStatus(session))
        page.title = String(localized: "Settings")
        page.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { _ in w.preferences = false })
        return page
      }
    }
    if w.showingRecoverySheet {
      sheets.show("recovery", from: self, clear: { w.showingRecoverySheet = false }) {
        LibraryRecoveryView(library: w, initialEntityID: w.recoveryFocusID)
      }
    }
    if w.exchanging {
      sheets.show("capture", from: self, clear: { w.exchanging = false }) {
        CaptureComposer(w: w, open: open, close: { w.exchanging = false })
      }
    }
    if w.transferring {
      sheets.show("transfer", from: self, clear: { w.transferring = false }) {
        TextExchange(w: w, rows: w.visible.filter { !$0.trashed && (!w.selecting || w.selection.contains($0.id)) }, open: open)
      }
    }
    if w.filesVisible {
      sheets.show("attachments", from: self, clear: { w.filesVisible = false }) { AttachmentBrowser(library: w, open: open) }
    }
    if let kind = w.managing {
      sheets.show("manage", from: self, clear: { w.managing = nil }) {
        CollectionEditor(domain: w.kind, kind: kind, catalog: w.catalog, error: w.error, save: w.saveGroup)
      }
    }
    if let record = w.editingSearch {
      sheets.show("search", from: self, clear: { w.editingSearch = nil }) { SearchFilters(library: w, record: record) }
    }
    #if NOTES
      if let board = w.openBoardTarget {
        sheets.show("board", from: self, clear: { w.openBoardTarget = nil }) { NoteBoard(w: w, id: board.id) }
      }
      if let focus = w.openGraphTarget {
        sheets.show("graph", from: self, clear: { w.openGraphTarget = nil }) { GraphSheet(w: w, focus: focus, projection: .backlinks) }
      }
      if let row = w.inspecting {
        sheets.show("inspect", from: self, clear: { w.inspecting = nil }) { NoteInspector(w: w, row: row) }
      }
    #elseif TASKS
      if w.composer.isPresented {
        sheets.show("compose", from: self, clear: { w.composer.dismiss() }) { TaskComposerView(w: w, coordinator: w.composer) }
      }
      if let mode = w.review {
        sheets.show("review", from: self, clear: { w.review = nil }) { TaskReview(w: w, mode: mode) }
      }
      if let group = w.repeatProject {
        sheets.show("repeatProject", from: self, clear: { w.repeatProject = nil }) { RepeatEditor(w: w, group: group) }
      }
      if let row = w.repeatTask {
        sheets.show("repeatTask", from: self, clear: { w.repeatTask = nil }) { RepeatEditor(w: w, task: row) }
      }
      if let panel = w.panel {
        sheets.show("panel", from: self, clear: { w.panel = nil }) { TaskChooser(w: w, panel: panel, tool: panel.tool) }
      }
      if let request = w.connection {
        sheets.show("connection", from: self, clear: { w.connection = nil }) {
          TaskConnectionPicker(w: w, rows: request.rows, tool: request.tool, close: { w.connection = nil })
        }
      }
      if w.managingLabels {
        sheets.show("labels", from: self, clear: { w.managingLabels = false }) { TaskLabelManagement(library: w) }
      }
      if let project = w.overview {
        sheets.show("overview", from: self, clear: { w.overview = nil }) {
          ProjectOverview(w: w, project: project, plan: project.planning ?? ProjectPlan())
        }
      }
      if let list = w.listSettingsTarget {
        sheets.show("list", from: self, clear: { w.listSettingsTarget = nil }) { ListSettingsSheet(w: w, list: list) }
      }
    #endif
  }
}

@MainActor
private final class PhoneSyncStatus: UIStackView {
  private let session: PhoneSession
  private let feedback: FeedbackCenter
  private let indicator: StatusIndicator
  private let status = UILabel()
  private let last = UILabel()
  private let error = UILabel()
  private let sync: UIButton
  private var observations = Set<AnyCancellable>()

  init(_ session: PhoneSession) {
    self.session = session
    feedback = session.library.feedback
    indicator = StatusIndicator(status: session.library.feedback.status)
    sync = UIButton(configuration: .tinted(), primaryAction: UIAction(title: String(localized: "Sync now")) { [session] _ in
      Task { await session.sync() }
    })
    super.init(frame: .zero)
    axis = .vertical
    spacing = 4
    addArrangedSubview(indicator)
    status.numberOfLines = 0
    addArrangedSubview(status)
    #if targetEnvironment(simulator)
      indicator.isHidden = true
      status.text = String(localized: "iCloud sync is unavailable in the simulator.")
    #else
      last.font = HaruTypography.supporting
      last.textColor = HaruColors.textSecondary
      error.numberOfLines = 0
      error.textColor = HaruColors.destructive
      for view in [last, sync, error] as [UIView] { addArrangedSubview(view) }
      Publishers.CombineLatest3(session.$busy, session.$lastSync, session.$problem).sink { [weak self] busy, date, problem in
        guard let self else { return }
        self.status.text = busy ? String(localized: "Syncing…") : problem == nil ? String(localized: "Enabled") : String(localized: "Sync needs attention")
        self.last.text = date.map { "Last synced " + $0.formatted(.relative(presentation: .named)) }
        self.last.isHidden = date == nil
        self.error.text = problem
        self.error.isHidden = problem == nil
        self.sync.isEnabled = !busy && session.library.ready
        self.sync.configuration?.showsActivityIndicator = busy
        self.renderFeedback()
      }.store(in: &observations)
      observeFeedback()
    #endif
  }
  required init(coder: NSCoder) { fatalError("Programmatic status") }

  private func observeFeedback() {
    withObservationTracking {
      _ = feedback.synchronizationStatus
      _ = feedback.status
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        self?.observeFeedback()
      }
    }
    renderFeedback()
  }

  private func renderFeedback() {
    #if targetEnvironment(simulator)
      indicator.isHidden = true
    #else
      if let item = feedback.synchronizationStatus {
        indicator.update(item: item)
      } else {
        indicator.update(status: feedback.status)
      }
      status.isHidden = !indicator.isHidden
    #endif
  }
}
