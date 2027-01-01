import Combine
import Observation
import SwiftUI
import UserNotifications

enum Scope: String, CaseIterable {
  case habits = "Habits"
  case habitHistory = "Habit history"
  case sessionHistory = "Session history"
  case all = "All"
  case inbox = "Inbox"
  case today = "Today"
  case upcoming = "Upcoming"
  case canceled = "Canceled"
  case done = "Done"
  case trash = "Trash"

  var label: String {
    switch self {
    case .habits, .habitHistory: String(localized: "Habits")
    case .sessionHistory: String(localized: "Sessions")
    case .all: String(localized: "All tasks")
    case .inbox: String(localized: "Inbox")
    case .today: String(localized: "Today")
    case .upcoming: String(localized: "Upcoming")
    case .canceled: String(localized: "Canceled")
    case .done: String(localized: "Completed")
    case .trash: String(localized: "Trash")
    }
  }
}
@MainActor final class TaskList: Library<Todo> {
  #if os(macOS)
    let accessory = ContextualSidebarState()
    let workspaceCalendar = AppleCalendar()
    var canOpenBeside: Bool { sourceLibrary == nil && secondPane == nil }
    var sidebarContext: String { graphFocus == nil ? viewPlaceKey : foldKey + ".graph" }
    var restrictedSidebar: Bool { isHistory || scope == .trash }
    @Published private var restrictedVisible = false
    var accessoryVisible: Bool {
      get { canOpenBeside && !showsTaskDetail && (restrictedSidebar ? restrictedVisible : rightSidebarVisible) }
      set {
        guard canOpenBeside && !showsTaskDetail else { return }
        cancelConfigurationDrag()
        if restrictedSidebar { restrictedVisible = newValue } else { rightSidebarVisible = newValue }
      }
    }
    func inspectProject(_ id: String) {
      guard canOpenBeside else { return }
      accessory.select(.properties, in: self)
      accessory.project = id
      accessoryVisible = true
    }
    weak var desktop: TaskWindowContent?
    var taskWindow: TaskWindowContent? { desktop ?? (sourceLibrary as? TaskList)?.desktop }
  #endif
  let githubWatcher = GitHubWatcher()
  @Published var scope = Scope.all { didSet { recordsChanged() } }
  @Published var group = "" { didSet { recordsChanged() } }
  @Published var repeatProject: CollectionRecord?
  @Published var overviewScrollTarget: String?
  var currentProject: CollectionRecord? {
    catalog.records.first { $0.kind == .project && $0.id == group }
  }
  func projectAction(_ group: CollectionRecord, copy: Bool) {
    guard !hasDrafts else {
      error = "Save drafts first."
      return
    }
    do {
      let destination = copy ? "group:" + UUID().uuidString : nil
      let copies = copy ? Dictionary(uniqueKeysWithValues: items.filter { $0.collectionID == group.id }.map {
        ($0.id.uuidString, UUID().uuidString)
      }) : nil
      let request = try Storage.Request(.tasks, .project(projectId: group.id, revision: Int64(group.revision),
        command: copy ? "duplicate" : "advance", name: copy ? group.name + " copy" : nil,
        destination: destination, copies: copies), now: Date())
      _ = try Storage.perform(request, as: Todo.self)
      notify_post(Kind.tasks.scheme + ".changed")
      reload()
      browse(group: destination ?? group.id)
    } catch { self.error = error.localizedDescription }
  }
  var templates: [CollectionRecord] {
    catalog.records.filter { $0.kind == .template && $0.blueprint != nil && $0.removed != true }
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }
  @discardableResult func template(_ id: String, revision: Int, saving: Bool) -> Bool {
    guard !hasDrafts else {
      error = "Save drafts first."
      return false
    }
    do {
      let oldIDs = Set(items.map(\.id))
      let oldGroups = Set(groups)
      let req = try Storage.Request(.tasks, .project(projectId: id, revision: Int64(revision),
        command: saving ? "saveTemplate" : "instantiate", name: nil, destination: nil, copies: nil), now: Date())
      _ = try Storage.perform(req, as: Todo.self)
      notify_post(Kind.tasks.scheme + ".changed")
      reload()
      if !saving {
        if let project = groups.first(where: { !oldGroups.contains($0) }) {
          browse(group: project)
        } else if let root = items.first(where: { !oldIDs.contains($0.id) && $0.parentID == nil }) {
          jump(root)
        }
      }
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }
  var widgetToken: Int32 = -1
  var widgetSync: Task<Void, Never>?
  var activityToken: Int32 = -1
  deinit {
    if widgetToken >= 0 { notify_cancel(widgetToken) }
    if activityToken >= 0 { notify_cancel(activityToken) }
  }
  @Published var selectedHabitID: String?
  @Published var habitPropertiesPresented = false
  @Published var addingHabitStep: String?
  var selectedHabit: CollectionRecord? {
    guard let id = selectedHabitID, selected == nil else { return nil }
    return catalog.records.first { $0.id == id && $0.kind == .habit && $0.trashed != true }
  }
  func openHabit(_ record: CollectionRecord) {
    checkpoint()
    endSelection()
    highlighted = nil
    selected = nil
    selectedHabitID = record.id
  }
  // Only explicit folds are serialized. Each drag owns its projection until
  // cancellation or the asynchronous move result, independent of native landing.
  @Published private var dragExpansions: [UInt64: Set<UUID>] = [:] {
    didSet { invalidateRows() }
  }
  var effectiveFolded: Set<UUID> {
    dragExpansions.values.reduce(folded) { $0.subtracting($1) }
  }

  func revealForDrop(_ id: UUID, session: UInt64) {
    guard folded.contains(id), dragExpansions[session]?.contains(id) != true else { return }
    dragExpansions[session, default: []].insert(id)
  }

  func finishDropExpansion(session: UInt64, destination: String? = nil) {
    guard let expanded = dragExpansions[session] else { return }
    var keep = Set<UUID>()
    var cursor = destination.flatMap(UUID.init(uuidString:))
    while let id = cursor, keep.insert(id).inserted {
      cursor = tasksByID[id]?.parentID.flatMap(UUID.init(uuidString:))
    }
    let retained = expanded.intersection(keep)
    if !retained.isEmpty {
      folded.subtract(retained)
      savePersistedFolds()
    }
    dragExpansions.removeValue(forKey: session)
  }

  @Published var folded = Set<UUID>() { didSet { invalidateRows() } }
  // Section disclosure changes only the rows shown in the list. Publishing
  // through TaskList would refresh every row, the toolbar and both sidebars.
  @Observable fileprivate final class SectionDisclosure {
    var folded = Set<String>()
  }
  private let disclosure = SectionDisclosure()
  var foldedSections: Set<String> {
    get { disclosure.folded }
    set { disclosure.folded = newValue }
  }
  private var completionOffsets: [UUID: Int] = [:]
  @Published var recentlyCompleted = Set<UUID>() {
    didSet {
      if recentlyCompleted.isEmpty { completionOffsets.removeAll() }
      invalidateRows()
    }
  }
  #if os(macOS)
    // A click begins editing in an already mounted cell. Keep the keyboard
    // target readable by commands without republishing the entire workspace.
    // Programmatic changes (including keyboard reveal) still notify observers.
    private var focusRow: UUID?
    private var renameRow: UUID?
    var highlighted: UUID? {
      get { focusRow }
      set {
        guard focusRow != newValue else { return }
        objectWillChange.send()
        focusRow = newValue
      }
    }
    var editingRowID: UUID? {
      get { renameRow }
      set {
        guard renameRow != newValue else { return }
        objectWillChange.send()
        renameRow = newValue
      }
    }
    func beginCellRename(_ id: UUID) {
      if let old = focusRow, old != id { objectWillChange.send() }
      focusRow = id
      renameRow = id
    }
  #else
    @Published var highlighted: UUID?
    @Published var editingRowID: UUID?
  #endif
  @Published var pendingChord: String?
  @Published var panel: TaskPanel?
  @Published var connection: TaskPanel?

  func dismissCompletionToast() -> Bool {
    guard feedback.confirmation?.kind == "tasks.confirmCompletion" else { return false }
    feedback.confirmation = nil
    return true
  }

  private func unfinishedSubtasks(of rows: [Todo]) -> Set<UUID> {
    let roots = Set(rows.filter { $0.completed == nil }.map(\.id))
    guard !roots.isEmpty else { return [] }
    return Set(
      descendants(of: Array(roots), include: { $0.canceled == nil })
        .lazy.filter { $0.completed == nil }.map(\.id)
    )
  }

  func confirmCompletion(_ rows: [Todo], resolve: @escaping ([Todo], Bool) -> Void) -> Bool {
    let unfinished = unfinishedSubtasks(of: rows)
    guard !unfinished.isEmpty else { return false }
    let title = rows.count == 1
      ? String(localized: "Complete “\(rows[0].name)”?")
      : String(localized: "Complete \(rows.count) tasks?")
    let detail = unfinished.count == 1
      ? String(localized: "1 subtask is unfinished.")
      : String(localized: "\(unfinished.count) subtasks are unfinished.")

    let choose: @MainActor (Bool) -> Void = { [weak self] all in
      guard let self else { return }
      let byID = self.tasksByID
      let current = rows.compactMap { byID[$0.id] }
      guard current.count == rows.count, zip(current, rows).allSatisfy({
        !$0.trashed && $0.completed == $1.completed && $0.canceled == $1.canceled
      }) else { return }
      if all && self.unfinishedSubtasks(of: current) != unfinished,
        self.confirmCompletion(current, resolve: resolve) { return }
      resolve(current, all)
    }
    feedback.confirmation = FeedbackConfirmation(
      kind: "tasks.confirmCompletion",
      title: title,
      message: detail,
      primaryAction: FeedbackAction(title: String(localized: "Complete all")) { choose(true) },
      secondaryAction: FeedbackAction(title: String(localized: "Complete parent only")) { choose(false) }
    )
    return true
  }

  private func activeDescendants(of rows: [Todo]) -> [Todo] {
    let roots = rows.filter { !$0.trashed }.map(\.id)
    guard !roots.isEmpty else { return [] }
    return descendants(of: roots)
  }

  private func confirmTrashWithSubtasks(
    _ rows: [Todo], resolve: @escaping ([Todo], Bool) -> Void
  ) -> Bool {
    let descendants = activeDescendants(of: rows)
    guard !descendants.isEmpty else { return false }
    let title = rows.count == 1
      ? String(localized: "Delete “\(rows[0].name)”?")
      : String(localized: "Delete \(rows.count) tasks?")
    let detail = descendants.count == 1
      ? String(localized: "1 subtask belongs to this task.")
      : String(localized: "\(descendants.count) subtasks belong to this task.")

    let choose: @MainActor (Bool) -> Void = { [weak self] deleteAll in
      guard let self else { return }
      let byID = self.tasksByID
      let current = rows.compactMap { byID[$0.id] }.filter { !$0.trashed }
      guard !current.isEmpty else { return }
      resolve(current, deleteAll)
    }

    feedback.confirmation = FeedbackConfirmation(
      kind: "tasks.confirmTrashSubtasks",
      title: title,
      message: detail,
      primaryAction: FeedbackAction(title: String(localized: "Delete all"), role: .destructive) { choose(true) },
      secondaryAction: FeedbackAction(title: String(localized: "Detach subtasks")) { choose(false) }
    )
    return true
  }
  @Published var overview: CollectionRecord?
  // Schedule validation and installation use the same ordered catalog.
  // Task-only generations must not repeat localized project sorting.
  private var projectCache: (revision: UUID, locale: Locale, projects: [CollectionRecord])?
  private var scheduleProjects: [CollectionRecord] {
    let locale = Locale.current
    if let projectCache, projectCache.revision == catalogRevision, projectCache.locale == locale {
      return projectCache.projects
    }
    let projects = catalog.groups(.project)
    projectCache = (catalogRevision, locale, projects)
    return projects
  }

  var workflows: [String: [Stage]] { workflows(in: scheduleProjects, catalog: catalog) }
  private func workflows(in projects: [CollectionRecord], catalog: Catalog) -> [String: [Stage]] {
    var result = ["": Stage.standard]
    for project in projects {
      result[project.id] = catalog.effectiveProject(for: project.id, setting: .workflow)?.planning?.stages
    }
    return result
  }
  func deadlineEnds(_ dayEnd: Date) -> [String: Date] {
    deadlineEnds(dayEnd, in: scheduleProjects, catalog: catalog)
  }
  private func deadlineEnds(_ dayEnd: Date, in projects: [CollectionRecord], catalog: Catalog) -> [String: Date] {
    guard scope == .today else { return [:] }
    var result = [String: Date]()
    for project in projects {
      if let days = catalog.effectiveRulesPlan(for: project.id)?.deadlineLead, (1...7).contains(days) {
        result[project.id] = Calendar.current.date(byAdding: .day, value: days, to: dayEnd)
      }
    }
    return result
  }
  private var propertyRecords: (revision: UUID, records: [String: CollectionRecord])?
  func propertyRecord(_ id: String?) -> CollectionRecord? {
    guard let id else { return nil }
    if propertyRecords?.revision != libraryRevision {
      propertyRecords = (libraryRevision, Dictionary(uniqueKeysWithValues: catalog.records.map { ($0.id, $0) }))
    }
    return propertyRecords?.records[id]
  }
  func project(_ row: Todo) -> ProjectPlan? {
    propertyRecord(row.collectionID)?.planning
  }
  func effectiveScale(for row: Todo) -> String? {
    catalog.effectiveRulesPlan(for: row.collectionID)?.scale
  }
  /// Resolves the effective owning collection ID for a task, inheriting from
  /// its parent task when a subtask has no direct collection ID.
  func effectiveCollectionID(for row: Todo) -> String? {
    if let cid = row.collectionID, !cid.isEmpty { return cid }
    var currentParent = row.parentID
    var seen = Set<String>()
    while let pid = currentParent, seen.insert(pid).inserted,
      let parentUUID = UUID(uuidString: pid),
      let parent = item(parentUUID)
    {
      if let cid = parent.collectionID, !cid.isEmpty { return cid }
      currentParent = parent.parentID
    }
    return nil
  }

  /// Returns the effective workflow stages for a task, or `nil` when the task
  /// belongs to Inbox or a project/list without an active workflow scheme.
  func effectiveWorkflowStages(for row: Todo) -> [Stage]? {
    catalog.effectiveWorkflowStages(for: effectiveCollectionID(for: row))
  }

  /// Whether this task belongs to an effective workflow scheme.
  func hasWorkflow(for row: Todo) -> Bool {
    effectiveWorkflowStages(for: row) != nil
  }

  func workflowStages(for row: Todo) -> [Stage] {
    effectiveWorkflowStages(for: row) ?? Stage.standard
  }
  func defaultActiveStage(for row: Todo) -> Stage {
    let stages = workflowStages(for: row)
    return stages.first { $0.category == "ready" }
      ?? stages.first { $0.category != "done" && $0.category != "canceled" }
      ?? stages.first
      ?? Stage.standard[1]
  }
  func stage(_ row: Todo) -> Stage {
    let stages = workflowStages(for: row)
    if let key = plan.stages?[row.id.uuidString] {
      return stages.first { $0.id == key }
        ?? Stage.standard.first { $0.id == key }
        ?? Stage(id: key, name: key, category: "started")
    }
    // Compact plans omit the ordinary ready state. Resolve through the task's
    // own workflow instead of assuming the literal standard "ready" id.
    if let status = row.status, !status.isEmpty {
      if let match = stages.first(where: { $0.id == status || $0.name == status }) {
        return match
      }
      if let match = Stage.standard.first(where: { $0.id == status || $0.name == status }) {
        return match
      }
    }
    return defaultActiveStage(for: row)
  }
  func lifecycleGlyph(for row: Todo) -> TaskLifecycleGlyph {
    guard let stages = effectiveWorkflowStages(for: row) else {
      if row.completed != nil { return .completed }
      if row.canceled != nil { return .canceled }
      return .checkbox
    }
    let resolved = stage(row)
    let defaultOpen = stages.first { $0.category == "ready" }
      ?? stages.first { $0.category != "done" && $0.category != "canceled" }
      ?? stages.first
      ?? Stage.standard[1]
    return TaskLifecycleGlyph.resolve(
      completed: row.completed != nil,
      canceled: row.canceled != nil,
      stage: resolved,
      defaultActiveStage: defaultOpen
    )
  }

  /// Single canonical presentation model for any task state control across Haru.
  func statePresentation(for row: Todo) -> TaskStatePresentation {
    let stages = effectiveWorkflowStages(for: row)
    return TaskStatePresentation.resolve(
      taskName: row.name,
      completed: row.completed != nil,
      canceled: row.canceled != nil,
      workflowStages: stages,
      resolvedStage: stages != nil ? stage(row) : nil
    )
  }

  func availableStages(for row: Todo) -> [Stage] {
    effectiveWorkflowStages(for: row) ?? Stage.standard
  }
  func availableStages(for rows: [Todo]) -> [Stage] {
    guard let first = rows.first else { return Stage.standard }
    return effectiveWorkflowStages(for: first) ?? Stage.standard
  }
  func stageColor(_ stage: Stage) -> Color {
    HaruColors.namedColor(stage.color) ?? Kind.tasks.tint
  }
  func jump(_ row: Todo) {
    receive(Kind.tasks.entityURL(row.id, canonical: true))

  }
  enum ViewIdentity: Hashable {
    case defaultView, saved(String), temporary(UUID)
  }
  private struct SessionKey: Hashable {
    let destination: String
    let identity: ViewIdentity
  }
  private enum Difference: Hashable {
    case filters, layout, grouping, sorting, properties, listOptions, boardOptions, timelineOptions
  }

  private struct Configuration {
    var criteria: SearchFilter
    var display: ListPresentation

    func matches(_ other: Self) -> Bool {
      differences(from: other).isEmpty
    }

    func differences(from other: Self) -> Set<Difference> {
      var result: Set<Difference> = []
      if !criteria.semanticallyMatchesCriteria(other.criteria) { result.insert(.filters) }
      let a = display.comparable
      let b = other.display.comparable
      if a.layout != b.layout { result.insert(.layout) }
      if a.sort != b.sort { result.insert(.sorting) }
      if a.grouping != b.grouping { result.insert(.grouping) }
      if a.listProperties != b.listProperties || a.boardProperties != b.boardProperties
        || a.boardDetails != b.boardDetails || a.statusLabelMode != b.statusLabelMode { result.insert(.properties) }
      if a.boardGrouping != b.boardGrouping || a.boardLanes != b.boardLanes || a.boardHidden != b.boardHidden
        || a.hiddenBoardColumns != b.hiddenBoardColumns { result.insert(.boardOptions) }
      if a.timelineGroup != b.timelineGroup || a.timelineScale != b.timelineScale || a.timelineColors != b.timelineColors
        || a.timelineWeekends != b.timelineWeekends || a.timelineCompleted != b.timelineCompleted { result.insert(.timelineOptions) }
      if a.showHabits != b.showHabits || a.habitsCollapsed != b.habitsCollapsed || a.showCompleted != b.showCompleted
        || a.includeSublists != b.includeSublists || a.nestSubtasks != b.nestSubtasks { result.insert(.listOptions) }
      return result
    }
  }
  private struct ViewSession {
    var baseline: Configuration?
    var working: Configuration
    var modified: Bool { baseline.map { !working.matches($0) } ?? false }
  }
  private var sessions: [SessionKey: ViewSession] = [:]
  private var activeViews: [String: ViewIdentity] = [:]
  private var temporaryOrder: [SessionKey] = []
  private var reconciledCatalog: UUID?
  private var deletingViewID: String?
  @Published private(set) var activeView = ViewIdentity.defaultView
  var selectedViewID: String? {
    if case .saved(let id) = activeView { return id }
    return nil
  }
  var temporaryViews: [ViewIdentity] {
    temporaryOrder.filter { $0.destination == viewKey }.map(\.identity)
  }
  private func key(_ identity: ViewIdentity) -> SessionKey {
    SessionKey(destination: viewKey, identity: identity)
  }
  private var foldKey: String {
    switch activeView {
    case .defaultView: viewKey
    case .saved(let id): viewKey + ".saved." + id
    case .temporary(let id): viewKey + ".temporary." + id.uuidString
    }
  }
  var viewPlaceKey: String { layout == .list ? foldKey : foldKey + "." + layout.rawValue }
  private var currentConfiguration: Configuration {
    Configuration(criteria: normalizedCriteria(filter), display: presentation)
  }
  private var defaultConfiguration: Configuration {
    Configuration(criteria: SearchFilter(), display: views.read(viewKey) ?? views.read(defaultKey) ?? ListPresentation())
  }
  private func configuration(_ record: CollectionRecord) -> Configuration {
    Configuration(criteria: normalizedCriteria(record.filter ?? SearchFilter()), display: display(for: record))
  }

  var hasActiveFilter: Bool {
    filter.hasCriteria
  }

  /// Applies a saved filter in place within the current destination, intersecting
  /// Q_effective = Q_destination ∧ Q_filter without changing destination or layout.
  func applySavedFilter(_ criteria: SearchFilter) {
    guard !showingOverview else { return }
    var next = normalizedCriteria(criteria)
    next.sort = filter.sort
    next.grouping = filter.grouping
    filter = next
  }

  func applyView(_ criteria: SearchFilter) {
    applySavedFilter(criteria)
  }

  /// Clears active filter predicates while preserving Display sort and grouping.
  func clearFilterCriteria() {
    guard !showingOverview else { return }
    if namedView != nil {
      browse(.all, criteria: SearchFilter())
      return
    }
    var next = SearchFilter()
    next.sort = filter.sort
    next.grouping = filter.grouping
    filter = next
  }

  var hasProjectOverview: Bool {
    canUseViews && currentProject.map(ProjectPortfolio.isProject) == true
  }

  // The task session stays installed behind the project surface. Its saved layout,
  // criteria, and dirty state are independent of this navigation choice.
  var showingOverview: Bool { displayState.overview && hasProjectOverview }

  func openProjectOverview() {
    guard hasProjectOverview, !showingOverview else { return }
    closeViewSearch()
    checkpoint()
    leavingRoute()
    cancelConfigurationDrag()
    endSelection()
    selected = nil
    graphFocus = nil
    graphSelection = []
    arrangingTasks = false
    displayState.overview = true
    #if os(macOS)
      taskWindow?.refresh(self)
    #endif
  }

  var canUseViews: Bool {
    namedView == nil && !isHistory && scope != .habits && scope != .trash && displayState.pane != .projects && attentionDrilldown == nil
  }

  var viewDestination: String { group.isEmpty ? scope.label : catalog.label(group) }

  func destinationKey(_ record: CollectionRecord) -> String {
    record.viewScope ?? "scope." + Scope.all.rawValue
  }

  func destinationTitle(_ record: CollectionRecord) -> String? {
    let key = destinationKey(record)
    if key.hasPrefix("list.") {
      let id = String(key.dropFirst(5))
      guard catalog.groups(.project).contains(where: { $0.id == id }) else { return nil }
      return catalog.label(id)
    }
    return Scope.allCases.first { "scope." + $0.rawValue == key }?.label
  }

  var savedViews: [CollectionRecord] {
    guard canUseViews else { return [] }
    return catalog.groups(.search).filter { destinationKey($0) == viewKey && $0.filter != nil }
      .sorted { ($0.viewPosition ?? 0) < ($1.viewPosition ?? 0) }
  }

  var selectedView: CollectionRecord? {
    guard let selectedViewID else { return nil }
    return savedViews.first { $0.id == selectedViewID }
  }

  private func display(for record: CollectionRecord) -> ListPresentation {
    record.viewPresentation ?? ListPresentation(
      sort: record.filter?.sort, grouping: record.filter?.grouping,
      layout: record.filter?.layout ?? TaskLayout.list.rawValue)
  }

  var viewModified: Bool { modified(activeView) }
  func modified(_ identity: ViewIdentity) -> Bool {
    guard let session = sessions[key(identity)] else { return false }
    if identity != activeView { return session.modified }
    return session.baseline.map { !currentConfiguration.matches($0) } ?? false
  }
  var canSaveView: Bool { canUseViews && !showingOverview && (viewModified || temporaryViews.contains(activeView)) }
  var viewConflict: Bool {
    guard let record = selectedView, let baseline = sessions[key(activeView)]?.baseline else { return false }
    return !baseline.matches(configuration(record))
  }

  func cancelConfigurationDrag() {
    let drag = DragSessionCoordinator.shared
    if !drag.activeTaskIDs.isEmpty { drag.cancelDrag() }
  }
  override func criteriaWillChange() { cancelConfigurationDrag() }
  override var routesOwnCriteria: Bool { true }
  override func leavingRoute() {
    guard !showingOverview else { return }
    rememberPlace(viewPlaceKey)
    folds[foldKey] = (folded, foldedSections)
    guard canUseViews else { return }
    sessions[key(activeView)]?.working = currentConfiguration
    activeViews[viewKey] = activeView
  }

  private func install(_ identity: ViewIdentity, initial: Configuration? = nil) {
    let target = key(identity)
    if sessions[target] == nil {
      let baseline: Configuration
      switch identity {
      case .defaultView: baseline = defaultConfiguration
      case .saved(let id):
        guard let record = savedViews.first(where: { $0.id == id }) else { return install(.defaultView) }
        baseline = configuration(record)
      case .temporary: return install(.defaultView)
      }
      sessions[target] = ViewSession(baseline: baseline, working: initial ?? baseline)
    }
    if let initial, sessions[target]?.modified == false { sessions[target]?.working = initial }
    guard let working = sessions[target]?.working else { return }
    activeView = identity
    activeViews[viewKey] = identity
    (folded, foldedSections) = folds[foldKey] ?? ([], [])
    recentlyCompleted.removeAll()
    applyConfiguration(working)
  }

  private func applyConfiguration(_ config: Configuration) {
    var next = config.criteria
    next.sort = config.display.sort
    next.grouping = config.display.grouping
    if next != filter { filter = next }
    restorePresentation(config.display)
  }

  func activateView(_ identity: ViewIdentity) {
    guard canUseViews, showingOverview || identity != activeView else { return }
    closeViewSearch()
    checkpoint()
    leavingRoute()
    restoreDestination {
      displayState.overview = false
      install(identity)
    }
    #if os(iOS)
      restorePlace(viewPlaceKey, rows: [])
    #else
      restorePlace(viewPlaceKey, rows: visible)
    #endif
  }

  func createTemporaryView() {
    guard canUseViews else { return }
    let identity = ViewIdentity.temporary(UUID())
    temporaryOrder.append(key(identity))
    sessions[key(identity)] = ViewSession(baseline: nil, working: defaultConfiguration)
    activateView(identity)
  }

  func discardTemporaryView() {
    guard case .temporary = activeView else { return }
    let target = key(activeView)
    activateView(.defaultView)
    sessions[target] = nil
    temporaryOrder.removeAll { $0 == target }
  }

  func revertView() {
    guard !showingOverview else { return }
    let target = key(activeView)
    guard var session = sessions[target], let baseline = session.baseline else { return }
    let saved = selectedView.map(configuration) ?? baseline
    session.baseline = saved
    session.working = saved
    sessions[target] = session
    let changes = saved.differences(from: currentConfiguration)
    if changes.isSubset(of: [.properties, .boardOptions]) {
      presentation = saved.display
      objectWillChange.send()
    } else {
      restoreDestination { applyConfiguration(saved) }
    }
  }

  func saveDefaultView() {
    guard canUseViews, !showingOverview, activeView == .defaultView, !hasActiveFilter else { return }
    guard views.write(presentation, to: viewKey) else {
      error = String(localized: "Could not save the default presentation.")
      return
    }
    sessions[key(activeView)] = ViewSession(baseline: currentConfiguration, working: currentConfiguration)
    objectWillChange.send()
  }

  // A catalog change can affect drafts in destinations other than the visible one.
  private func reconcileViews() {
    guard reconciledCatalog != catalogRevision else { return }
    reconciledCatalog = catalogRevision
    if canUseViews { sessions[key(activeView)]?.working = currentConfiguration }
    let records = Dictionary(catalog.groups(.search).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    for (target, session) in sessions {
      guard case .saved(let id) = target.identity else { continue }
      let visible = canUseViews && target == key(activeView)
      if let record = records[id], destinationKey(record) == target.destination, record.filter != nil {
        let incoming = configuration(record)
        guard session.baseline?.matches(incoming) != true,
          !session.modified || session.working.matches(incoming) else { continue }
        sessions[target] = ViewSession(baseline: incoming, working: incoming)
        if visible && !session.working.matches(incoming) { applyConfiguration(incoming) }
      } else {
        sessions[target] = nil
        var replacement = ViewIdentity.defaultView
        if session.modified && deletingViewID != id {
          replacement = .temporary(UUID())
          let draft = SessionKey(destination: target.destination, identity: replacement)
          sessions[draft] = ViewSession(baseline: nil, working: session.working)
          temporaryOrder.append(draft)
        }
        if activeViews[target.destination] == target.identity { activeViews[target.destination] = replacement }
        if visible { install(replacement) }
      }
    }
  }

  func openSavedView(_ record: CollectionRecord) {
    let key = destinationKey(record)
    guard destinationTitle(record) != nil else { return }
    if key != viewKey || !canUseViews {
      if key.hasPrefix("list.") { browse(group: String(key.dropFirst(5))) }
      else if let scope = Scope.allCases.first(where: { "scope." + $0.rawValue == key }) { browse(scope) }
    }
    selectView(record)
  }

  func selectView(_ record: CollectionRecord?) {
    if let record, destinationKey(record) != viewKey { return }
    activateView(record.map { .saved($0.id) } ?? .defaultView)
  }

  @discardableResult func saveView(named rawName: String, updating: CollectionRecord? = nil,
                                   overwrite: Bool = false) -> Bool {
    if let updating {
      guard let latest = selectedView, latest.id == updating.id, latest.revision == updating.revision,
        overwrite || !viewConflict else { return false }
    }
    let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard canUseViews, !showingOverview, !name.isEmpty else { return false }
    var record = updating ?? CollectionRecord(kind: .search, name: name)
    record.viewScope = viewKey
    record.viewPresentation = presentation
    record.filter = normalizedCriteria(filter)
    if updating == nil { record.viewPosition = (savedViews.last?.viewPosition ?? 0) + 1 }
    guard saveGroup(record) else {
      let failure = error
      reload()
      error = failure
      return false
    }
    let old = key(activeView)
    if case .temporary = activeView {
      temporaryOrder.removeAll { $0 == old }
      sessions[old] = nil
    } else if updating == nil {
      sessions[old]?.working = currentConfiguration
    }
    activeView = .saved(record.id)
    activeViews[viewKey] = activeView
    sessions[key(activeView)] = ViewSession(baseline: currentConfiguration, working: currentConfiguration)
    return true
  }

  func duplicateView(_ record: CollectionRecord) {
    let copy = CollectionRecord(kind: .search, filter: record.filter, viewScope: viewKey,
      viewPresentation: display(for: record), viewPosition: (savedViews.last?.viewPosition ?? 0) + 1,
      name: record.name + " copy")
    saveGroup(copy)
  }

  func moveView(_ id: String, to target: String) -> Bool {
    var rows = savedViews
    guard let from = rows.firstIndex(where: { $0.id == id }),
      let to = rows.firstIndex(where: { $0.id == target }), from != to else { return false }
    let moved = rows.remove(at: from)
    rows.insert(moved, at: to)
    let lower: Double? = to > 0 ? rows[to - 1].viewPosition ?? 0 : nil
    let upper: Double? = to + 1 < rows.count ? rows[to + 1].viewPosition ?? 0 : nil
    var next = moved
    let rank: Double
    switch (lower, upper) {
    case let (a?, b?): rank = (a + b) / 2
    case let (a?, nil): rank = a + 1
    case let (nil, b?): rank = b - 1
    case (nil, nil): return false
    }
    if rank != lower && rank != upper {
      next.viewPosition = rank
      return saveGroup(next)
    }
    // Equal ranks can occur when merging devices or ordering legacy searches.
    for (index, var row) in rows.enumerated() {
      row.viewPosition = Double(index)
      if !saveGroup(row) { return false }
    }
    return true
  }

  @discardableResult func renameView(_ record: CollectionRecord, to rawName: String) -> Bool {
    let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    var updated = record
    updated.name = trimmed
    return saveGroup(updated)
  }

  @discardableResult func deleteView(_ record: CollectionRecord) -> Bool {
    var removed = record
    removed.removed = true
    deletingViewID = record.id
    defer { deletingViewID = nil }
    guard saveGroup(removed) else { return false }
    if selectedViewID == record.id { selectView(nil) }
    return true
  }

  private func normalizedCriteria(_ source: SearchFilter) -> SearchFilter {
    var result = source.criteriaOnly
    guard let rule = result.rule else { return result }
    let terms = rule.op == "all" && !rule.exclude ? rule.children ?? [rule] : [rule]
    var unique: [TaskRule] = []
    for term in terms {
      if term.children == nil && term.op == "is" && !term.exclude {
        if term.field == "tag" && result.tag == term.value { continue }
        if term.field == "collectionID" && result.collection == term.value { continue }
      }
      if !unique.contains(where: { $0.semanticallyEquals(term) }) { unique.append(term) }
    }
    if unique.count != terms.count {
      result.rule = unique.count > 1 ? TaskRule(op: "all", children: unique) : unique.first
    }
    return result
  }

  var activeRuleConditions: [TaskRule] {
    guard let rule = filter.rule else { return [] }
    if let children = rule.children, rule.op == "all", !rule.exclude {
      return children
    }
    return [rule]
  }

  struct FilterCondition: Identifiable {
    let id: String
    let label: String
    var values: [TaskRule] = []
  }

  // Preserve arbitrary advanced expressions as a unit. Only homogeneous OR groups
  // can be edited as multiple selections without changing their meaning.
  var filterConditions: [FilterCondition] {
    var result: [FilterCondition] = []
    func add(_ id: String, _ label: String, values: [TaskRule] = []) {
      result.append(FilterCondition(id: id, label: label, values: values))
    }
    if !filter.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      add("text", "“\(filter.text)”")
    }
    if filter.titleOnly { add("titleOnly", "Title only") }
    if filter.descendants == true { add("descendants", "Include descendants") }
    if filter.starred { add("starred", "Pinned") }
    if filter.filesOnly { add("filesOnly", "With attachments") }
    if let start = filter.start { add("start", "From \(start.formatted(date: .abbreviated, time: .omitted))") }
    if let end = filter.end { add("end", "Before \(end.formatted(date: .abbreviated, time: .omitted))") }
    for rule in contextualRules {
      let values = rule.children ?? [rule]
      if let first = values.first, rule.children == nil || (rule.op == "any" && !rule.exclude),
        values.allSatisfy({ $0.children == nil && $0.field == first.field }),
        !result.contains(where: { $0.id == first.field })
      {
        add(first.field, ruleConditionLabel(rule), values: values)
      } else {
        add(rule.id.uuidString, ruleConditionLabel(rule))
      }
    }
    return result
  }

  private var contextualRules: [TaskRule] {
    var rules = activeRuleConditions
    for (field, value) in [("tag", filter.tag), ("collectionID", filter.collection)] {
      guard let value else { continue }
      let leaf = TaskRule(field: field, value: value)
      if !rules.contains(where: { $0.semanticallyEquals(leaf) }) { rules.append(leaf) }
    }
    return rules
  }

  func selectedValues(_ field: String) -> [TaskRule] {
    filterConditions.first { $0.id == field }?.values ?? []
  }

  func toggleFilterValue(_ value: TaskRule) {
    var values = selectedValues(value.field)
    if let index = values.firstIndex(where: { $0.semanticallyEquals(value) }) {
      values.remove(at: index)
    } else {
      values.append(value)
    }
    replaceCondition(value.field, with: values)
  }

  func replaceCondition(_ key: String, with values: [TaskRule] = []) {
    guard !showingOverview else { return }
    var next = filter
    switch key {
    case "text": next.text = ""
    case "titleOnly": next.titleOnly = false
    case "descendants": next.descendants = nil
    case "starred": next.starred.toggle()
    case "filesOnly": next.filesOnly.toggle()
    case "start": next.start = nil
    case "end": next.end = nil
    default:
      var rules = activeRuleConditions
      if let index = rules.firstIndex(where: { rule in
        if rule.id.uuidString == key { return true }
        guard let children = rule.children else { return rule.field == key }
        return rule.op == "any" && !rule.exclude && children.allSatisfy { $0.children == nil && $0.field == key }
      }) { rules.remove(at: index) }
      let single = values.count == 1 && values[0].op == "is" && !values[0].exclude
      if key == "tag" { next.tag = single ? values[0].value : nil }
      if key == "collectionID" { next.collection = single ? values[0].value : nil }
      if values.count > 1 {
        rules.append(TaskRule(op: "any", children: values))
      } else if let value = values.first, !(single && (key == "tag" || key == "collectionID")) {
        rules.append(value)
      }
      next.rule = rules.count > 1 ? TaskRule(op: "all", children: rules) : rules.first
    }
    filter = next
  }

  func ruleConditionLabel(_ rule: TaskRule) -> String {
    if let children = rule.children {
      let sep = rule.op == "any" ? " or " : " · "
      let inner = children.map(ruleConditionLabel).joined(separator: sep)
      return rule.exclude ? "Not (\(inner))" : inner
    }
    let prefix = rule.exclude ? "Not " : ""
    switch rule.field {
    case "status":
      let allStages = Stage.standard + catalog.groups(.project).flatMap { $0.planning?.stages ?? [] }
      let stageName = allStages.first(where: { $0.id == rule.value })?.name ?? rule.value.capitalized
      return "\(prefix)Status: \(stageName)"
    case "priority":
      if rule.op == "empty" { return "\(prefix)Priority: None" }
      let name = rule.value == "3" ? "High" : rule.value == "2" ? "Medium" : rule.value == "1" ? "Low" : rule.value
      let opPrefix = rule.op == "min" ? "≥ " : rule.op == "max" ? "≤ " : ""
      return "\(prefix)Priority: \(opPrefix)\(name)"
    case "date":
      if rule.op == "empty" { return "\(prefix)Due: None" }
      if rule.op == "before" && rule.value == "0" { return "\(prefix)Due: Overdue" }
      if rule.op == "is" && rule.value == "0" { return "\(prefix)Due: Today" }
      if rule.op == "through" && rule.value == "6" { return "\(prefix)Due: This week" }
      return "\(prefix)Due: \(rule.op) \(rule.value)d"
    case "recurring":
      return rule.exclude ? "Non-recurring" : "Recurring"
    case "blocked":
      return rule.exclude ? "Not blocked" : "Blocked"
    case "blocking":
      return rule.exclude ? "Not blocking others" : "Blocking others"
    case "waiting":
      return rule.exclude ? "Not waiting" : "Waiting"
    case "available":
      return rule.exclude ? "Unavailable" : "Available"
    case "parent":
      return rule.exclude ? "No subtasks" : "Has subtasks"
    case "subtask":
      return rule.exclude ? "Top-level tasks" : "Subtasks"
    case "tag":
      return "\(prefix)Label: \(catalog.label(rule.value))"
    case "collectionID":
      return "\(prefix)List: \(catalog.label(rule.value))"
    case "duration", "reserved":
      let metric = rule.field == "reserved" ? "Reserved" : "Estimate"
      if rule.op == "empty" { return "\(prefix)\(metric): Unset" }
      let opStr = rule.op == "min" ? "≥ " : rule.op == "max" ? "≤ " : ""
      return "\(prefix)\(metric): \(opStr)\(rule.value)m"
    case "effort":
      if rule.op == "empty" { return "\(prefix)Effort: Unset" }
      let opStr = rule.op == "min" ? "≥ " : rule.op == "max" ? "≤ " : ""
      return "\(prefix)Effort: \(opStr)\(rule.value)pt"
    default:
      return "\(prefix)\(rule.field.capitalized)"
    }
  }

  func filterSummary(_ criteria: SearchFilter?) -> String {
    guard let criteria else { return "" }
    var parts: [String] = []
    let trimmedText = criteria.text.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedText.isEmpty { parts.append("“\(trimmedText)”") }
    if let listID = criteria.collection { parts.append("List: \(catalog.label(listID))") }
    if let tagID = criteria.tag { parts.append("Label: \(catalog.label(tagID))") }
    if criteria.starred { parts.append("Pinned") }
    if criteria.filesOnly { parts.append("With attachments") }
    if let start = criteria.start {
      parts.append("From \(start.formatted(date: .abbreviated, time: .omitted))")
    }
    if let end = criteria.end {
      parts.append("Before \(end.formatted(date: .abbreviated, time: .omitted))")
    }
    if let rule = criteria.rule {
      if let children = rule.children, rule.op == "all", !rule.exclude {
        parts.append(contentsOf: children.map(ruleConditionLabel))
      } else {
        parts.append(ruleConditionLabel(rule))
      }
    }
    return parts.joined(separator: " · ")
  }
  func restructure(_ row: Todo, _ command: String, target: Todo? = nil) -> Bool {
    guard !hasDrafts else {
      error = "Save drafts first."
      return false
    }
    do {
      let request = try Storage.Request(.tasks, .restructure(id: row.id.uuidString, revision: Int64(row.revision), command: command, destination: target?.id.uuidString, targetRevision: target.map { Int64($0.revision) }), now: Date())
      guard let dest = try Storage.perform(request, as: Todo.self).name else { return false }
      notify_post(Kind.tasks.scheme + ".changed")
      reload()
      if command == "promote" {
        browse(group: dest)
      } else if command != "checklist", let next = item(UUID(uuidString: dest)) {
        jump(next)
      }
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }
  enum AttentionDrilldown: String, Identifiable {
    case overdue = "Overdue tasks"
    case stalled = "Stalled tasks"
    case blocked = "Blocked tasks"
    var id: String { rawValue }
  }
  enum ContextualSelection: Equatable {
    case none
    case habit(String)
    case task(UUID)
    case tasks(Set<UUID>)
    case project(String)
  }
  enum FocusTimerMode: String, CaseIterable, Hashable, Codable {
    case pomodoro
    case countdown
    case stopwatch
    var title: String {
      switch self {
      case .pomodoro: "Pomodoro"
      case .countdown: "Countdown"
      case .stopwatch: "Stopwatch"
      }
    }
  }
  struct StandaloneFocusSession: Codable, Equatable {
    var habitID: String?
    var sessionID: UUID?
    var habitDay: String?
    var start: Date
    let mode: FocusTimerMode
    let minutes: Int?
    var pausedAt: Date?
    var phases: [FocusPhase] {
      (try? FocusPhase.plan(start: start, rounds: mode == .pomodoro ? minutes : nil,
        countdown: mode == .countdown ? minutes : nil)) ?? []
    }
    var endDate: Date? { phases.last?.end }
  }
  struct StandaloneFocusRecord: Codable, Equatable, Identifiable {
    var id = UUID()
    let start: Date
    let end: Date
  }

  private static let standaloneFocusKey = "HaruStandaloneFocusSession"
  private static let standaloneFocusHistoryKey = "HaruStandaloneFocusHistory"

  typealias ListPresentation = TaskViewPresentation
  struct ListSummary: Equatable {
    let listID: String
    let includeDescendants: Bool
    let openCount: Int
    let completedCount: Int
    var totalCount: Int { openCount + completedCount }
    var progress: Double? {
      totalCount > 0 ? Double(completedCount) / Double(totalCount) : nil
    }
    let openDuration: Int
    let estimatedOpenCount: Int
    let unestimatedOpenCount: Int
    let openEffort: Int
    let completedEffort: Int
    let historicalCompletions: Int
    let childHealthCounts: [String: Int]
    let derivedStart: Date?
    let derivedTarget: Date?
  }

  private static let listPresentationKey = "HaruListPresentationV1"
  private static let expandedListsKey = "HaruExpandedListsV1"

  @Published var expandedLists: Set<String> = {
    guard Storage.benchmarkRoot == nil,
      let saved = UserDefaults.standard.stringArray(forKey: "HaruExpandedListsV1")
    else { return [] }
    return Set(saved)
  }() {
    didSet {
      guard Storage.benchmarkRoot == nil else { return }
      UserDefaults.standard.set(Array(expandedLists), forKey: Self.expandedListsKey)
    }
  }

  @Published var listSettingsTarget: CollectionRecord?
  var supportsTimeline: Bool { !group.isEmpty || scope == .all || scope == .upcoming }
  @Published var arrangingTasks = false
  // A layout choice should update readers of the layout (including the
  // toolbar and split-pane restoration), not every observed task row.
  @Observable fileprivate final class Display {
    var overview = false
    var layout = TaskLayout.list
    // List, Board and Matrix share one pane. Keep the rest of the window
    // independent of which member of that pane is currently visible.
    var pane = TaskLayout.list
    var savedLayout = TaskLayout.list.rawValue
    var preferences = ListPresentation()
  }
  private let displayState = Display()
  private var displayedLayout: TaskLayout {
    get { displayState.layout }
    set {
      displayState.layout = newValue
      let pane: TaskLayout = newValue == .board || newValue == .matrix ? .list : newValue
      if displayState.pane != pane { displayState.pane = pane }
      #if os(macOS)
        taskWindow?.refresh(self)
      #endif
    }
  }
  var paneLayout: TaskLayout { showingOverview ? .overview : displayState.pane }
  private var presentation: ListPresentation {
    get {
      var value = displayState.preferences
      value.layout = displayState.savedLayout
      return value
    }
    set {
      let old = displayState.preferences
      cancelConfigurationDrag()
      if old.sort != newValue.sort || old.grouping != newValue.grouping
        || old.includeSublists != newValue.includeSublists || old.showCompleted != newValue.showCompleted
        || old.nestSubtasks != newValue.nestSubtasks {
        invalidateRows()
      }
      displayState.savedLayout = newValue.layout
      var options = newValue
      options.layout = TaskLayout.list.rawValue
      if options != old {
        displayState.preferences = options
        #if os(macOS)
          taskWindow?.refresh(self)
        #endif
      }
    }
  }
  var boardColumns: [String: String] = [:]
  var timelinePositions: [String: (date: Date, collapsed: Set<String>)] = [:]
  private var folds: [String: (Set<UUID>, Set<String>)] = [:]
  var viewKey: String {
    if paneLayout == .projects { return "portfolio" }
    if namedView == "calendar" && paneLayout == .calendar { return "calendar" }
    return namedView ?? (group.isEmpty ? "scope." + scope.rawValue : "list." + group)
  }
  private var defaultKey: String { group.isEmpty || namedView != nil ? "default.scope" : "default.project" }
  @Published private(set) var graphFocus: UUID?
  @Published var graphSelection = Set<UUID>()

  func showGraph(_ id: UUID?) {
    checkpoint()
    selectedHabitID = nil
    if id == nil && (isHistory || scope == .trash) { browse(.all) }
    selecting = false
    selected = nil
    graphFocus = id
    graphSelection = Set([id].compactMap { $0 })
    #if os(iOS)
      displayedLayout = .graph
    #else
      if id == nil { displayedLayout = .graph }
    #endif
    arrangingTasks = false
  }

  func returnToGraphTask() {
    guard let id = graphFocus, item(id) != nil else { return }
    checkpoint()
    graphFocus = nil
    graphSelection = []
    highlighted = nil
    selected = id
  }

  var layout: TaskLayout {
    get { showingOverview ? .overview : displayedLayout }
    set {
      if newValue == .overview { openProjectOverview(); return }
      guard !showingOverview, supported(newValue) else { return }
      guard displayedLayout != newValue || displayState.savedLayout != newValue.rawValue
        || graphFocus != nil || arrangingTasks else { return }
      let timelineChanged = (displayedLayout == .timeline) != (newValue == .timeline)
      checkpoint()
      rememberPlace(viewPlaceKey)
      if graphFocus != nil { graphFocus = nil }
      if !graphSelection.isEmpty { graphSelection = [] }
      displayedLayout = newValue
      if newValue != .timeline && arrangingTasks { arrangingTasks = false }
      update(\.layout, newValue.rawValue, afterUpdate: true)
      if timelineChanged && timelineCompleted { recordsChanged() }
      if newValue == .list { restorePlace(viewPlaceKey, rows: []) }
    }
  }

  private func supported(_ value: TaskLayout) -> Bool {
    #if os(iOS)
      if value == .calendar { return false }
    #endif
    return !isHistory && scope != .habits && scope != .trash && value != .projects
      && value != .overview
      && (value != .timeline || supportsTimeline)
  }

  private var persistsDisplayImmediately: Bool {
    activeView == .defaultView && (namedView != nil || isHistory || scope == .trash || isHabitScope)
  }

  private func update<Value>(_ field: WritableKeyPath<ListPresentation, Value>, _ value: Value, afterUpdate: Bool = false) {
    presentation[keyPath: field] = value
    if persistsDisplayImmediately { views.write(presentation, to: viewKey, afterUpdate: afterUpdate) }
  }

  func clearDisplayOrder() {
    setSort(nil)
    setGrouping(nil)
  }

  func setSort(_ value: String?) {
    filter.sort = value
    update(\.sort, value)
  }

  func setGrouping(_ value: String?) {
    filter.grouping = value
    update(\.grouping, value)
    recordsChanged()
  }

  var includeSublists: Bool {
    get { displayState.preferences.includeSublists }
    set { update(\.includeSublists, newValue); recordsChanged() }
  }
  var isHabitScope: Bool { scope == .habits || scope == .habitHistory }
  var showHabits: Bool {
    get { displayState.preferences.showHabits ?? true }
    set { update(\.showHabits, newValue) }
  }
  var habitsCollapsed: Bool {
    get { displayState.preferences.habitsCollapsed ?? false }
    set { update(\.habitsCollapsed, newValue) }
  }
  var showCompletedInList: Bool {
    get { displayState.preferences.showCompleted }
    set { update(\.showCompleted, newValue); recordsChanged() }
  }
  /// Configurable nested vs flat subtask presentation for All tasks.
  var nestSubtasksInList: Bool {
    get { displayState.preferences.nestSubtasks ?? true }
    set { update(\.nestSubtasks, newValue) }
  }
  /// Flat views (Today, Upcoming, Search, or All tasks set to Flat) present
  /// subtasks independently with lightweight parent context rather than as a nested outline.
  var isFlatSubtaskView: Bool {
    if !query.isEmpty { return true }
    if scope == .today || scope == .upcoming { return true }
    if scope == .all && group.isEmpty && !nestSubtasksInList { return true }
    return false
  }
  /// Temporary parent ID for the inline subtask creation row inside the task list.
  @Published var inlineSubtaskParentID: UUID?
  var boardGrouping: String {
    get { displayState.preferences.boardGrouping ?? "Status" }
    set { update(\.boardGrouping, newValue) }
  }
  var boardLanes: String {
    get { displayState.preferences.boardLanes ?? "None" }
    set { update(\.boardLanes, newValue) }
  }
  var listProperties: Set<TaskPropertyKey> {
    get {
      if let saved = displayState.preferences.listProperties {
        return TaskPropertyKey.migrated(saved)
      }
      var keys = Set<TaskPropertyKey>.defaultList
      if scope == .today || scope == .upcoming { keys.insert(.estimate) }
      if currentProject != nil { keys.formUnion([.effort, .milestone]) }
      if isHistory { keys.remove(.created) }
      return keys
    }
    set {
      let mode: TaskStatusLabelMode = newValue.contains(.status)
        ? (statusLabelMode == .iconOnly ? .automatic : statusLabelMode) : .iconOnly
      setListProperties(newValue, mode: mode)
    }
  }
  private func setListProperties(_ keys: Set<TaskPropertyKey>, mode: TaskStatusLabelMode) {
    var value = presentation
    value.listProperties = Set(keys.map(\.rawValue))
    value.statusLabelMode = mode
    presentation = value
    if persistsDisplayImmediately { views.write(value, to: viewKey) }
  }
  /// True when list properties have not been explicitly customized by the user,
  /// allowing compact subtask metadata suppression without overriding deliberate settings.
  var usesDefaultListProperties: Bool {
    displayState.preferences.listProperties == nil
  }
  var statusLabelMode: TaskStatusLabelMode {
    get {
      if let saved = displayState.preferences.statusLabelMode {
        return saved
      }
      return listProperties.contains(.status) ? .automatic : .iconOnly
    }
    set {
      var props = listProperties
      if newValue == .iconOnly {
        props.remove(.status)
      } else {
        props.insert(.status)
      }
      setListProperties(props, mode: newValue)
    }
  }
  var boardProperties: Set<TaskPropertyKey> {
    get {
      if let saved = displayState.preferences.boardProperties {
        return TaskPropertyKey.migrated(saved)
      }
      return displayState.preferences.boardDetails == false ? .compactBoard : .defaultBoard
    }
    set { update(\.boardProperties, Set(newValue.map(\.rawValue))) }
  }
  var hiddenBoardColumnIDs: Set<String> {
    get { displayState.preferences.hiddenBoardColumns?[boardGrouping] ?? [] }
    set {
      var groups = displayState.preferences.hiddenBoardColumns ?? [:]
      groups[boardGrouping] = newValue.isEmpty ? nil : newValue
      update(\.hiddenBoardColumns, groups.isEmpty ? nil : groups)
    }
  }
  var boardHidden: Bool {
    get { displayState.preferences.boardHidden ?? false }
    set { update(\.boardHidden, newValue) }
  }
  var timelineGroup: String? {
    get { displayState.preferences.timelineGroup }
    set { update(\.timelineGroup, newValue) }
  }
  var timelineScale: Double? {
    get { displayState.preferences.timelineScale }
    set { update(\.timelineScale, newValue) }
  }
  var timelineColors: Bool {
    get { displayState.preferences.timelineColors ?? true }
    set { update(\.timelineColors, newValue) }
  }
  var timelineWeekends: Bool {
    get { displayState.preferences.timelineWeekends ?? true }
    set { update(\.timelineWeekends, newValue) }
  }
  var timelineCompleted: Bool {
    get { displayState.preferences.timelineCompleted ?? false }
    set { update(\.timelineCompleted, newValue); recordsChanged() }
  }
  enum FocusPresentationRequest: Equatable {
    case start(taskID: UUID)
    case startFromCollection(taskID: UUID)
    case manageActiveSession
  }
  @Published var focusRequest: FocusPresentationRequest?

  var focusOwner: TaskList { sourceLibrary as? TaskList ?? self }

  func focusBinding(_ request: FocusPresentationRequest) -> Binding<Bool> {
    Binding(get: { self.focusRequest == request }, set: { presented in
      if !presented && self.focusRequest == request { self.focusRequest = nil }
    })
  }

  var requestedFocusTask: UUID? {
    switch focusRequest {
    case .start(let id), .startFromCollection(let id): id
    default: nil
    }
  }

  func canRequestFocus(for id: UUID) -> Bool {
    guard !focusOwner.hasActiveFocus, let task = item(id), !task.trashed,
      task.completed == nil, task.canceled == nil, !isReadOnly(id) else { return false }
    if case .tasks = contextualSelection { return false }
    return true
  }

  var canOpenFocus: Bool {
    let owner = focusOwner
    return owner.hasActiveFocus || owner.prospectiveFocusTarget.map { owner.activePane.canRequestFocus(for: $0) } == true
  }

  func requestFocus(for taskID: UUID? = nil, fromDuration: Bool = false) {
    let owner = focusOwner
    let pane = taskID == nil ? owner.activePane : self
    let presenter: TaskList
    let request: FocusPresentationRequest
    if owner.hasActiveFocus {
      presenter = owner
      request = .manageActiveSession
    } else {
      guard let id = taskID ?? owner.prospectiveFocusTarget, pane.canRequestFocus(for: id) else { return }
      presenter = pane
      request = fromDuration || pane.showsTaskDetail ? .start(taskID: id) : .startFromCollection(taskID: id)
    }
    presenter.focusRequest = request
    #if os(iOS)
      presenter.review = .focus
    #endif
  }
  @Published var rightSidebarVisible: Bool = UserDefaults.standard.object(
    forKey: "TaskRightSidebarVisible") as? Bool ?? false {
    didSet {
      UserDefaults.standard.set(rightSidebarVisible, forKey:
        sourceLibrary == nil ? "TaskRightSidebarVisible" : "TaskSplitInspectorVisible")
    }
  }

  func openPortfolio() {
    browse(.all, named: "portfolio")
    displayedLayout = .projects
  }

  func openCalendar() {
    if !canUseViews { browse(.all) }
    if showingOverview { activateView(activeView) }
    selected = nil
    layout = .calendar
  }

  func displaySearchResults() {
    graphFocus = nil
    graphSelection = []
    displayedLayout = .list
    arrangingTasks = false
    if timelineCompleted { recordsChanged() }
  }

  func useViewAsDefault() { views.write(presentation, to: defaultKey) }

  func resetView() {
    guard !showingOverview else { return }
    checkpoint()
    if activeView != .defaultView { revertView(); return }
    views.reset(viewKey)
    sessions[key(.defaultView)] = ViewSession(baseline: defaultConfiguration, working: defaultConfiguration)
    restorePresentation()
  }

  private func restorePresentation(_ working: ListPresentation? = nil) {
    graphFocus = nil
    graphSelection = []
    let inherited: ListPresentation = views.read(defaultKey) ?? ListPresentation()
    presentation = working ?? views.read(viewKey) ?? inherited
    // Old records can still name Overview. Use a List for their task pill
    // while preserving the original value until an explicit layout edit.
    let requested = TaskLayout(rawValue: presentation.layout) ?? .list
    displayedLayout = supported(requested) ? requested : .list
    arrangingTasks = false
    var criteria = filter
    criteria.sort = presentation.sort
    criteria.grouping = presentation.grouping
    filter = criteria
    recordsChanged()
  }

  private func migrateListViews() {
    guard Storage.benchmarkRoot == nil, !Kind.isTest,
      ProcessInfo.processInfo.environment["HARU_TEST_DIR"] == nil,
      let data = UserDefaults.standard.data(forKey: Self.listPresentationKey),
      let old = try? JSONDecoder().decode([String: ListPresentation].self, from: data)
    else { return }
    for (id, value) in old {
      let existing: ListPresentation? = views.read("list." + id)
      if existing == nil { views.write(value, to: "list." + id) }
    }
    UserDefaults.standard.removeObject(forKey: Self.listPresentationKey)
  }

  var currentListHasChildren: Bool {
    guard !group.isEmpty else { return false }
    return !catalog.listChildren(of: group).isEmpty
  }

  var activeListIDs: Set<String> { activeListIDs(in: catalog) }
  private func activeListIDs(in catalog: Catalog) -> Set<String> {
    guard !group.isEmpty else { return [] }
    if !catalog.listChildren(of: group).isEmpty && includeSublists {
      return catalog.listSubtreeIDs(of: group)
    }
    return [group]
  }

  func toggleListExpanded(_ id: String) {
    if !expandedLists.insert(id).inserted {
      expandedLists.remove(id)
    }
  }

  func expandAncestors(of id: String) {
    for ancestor in catalog.listAncestors(of: id) {
      expandedLists.insert(ancestor.id)
    }
  }

  private var summaryRevision: UUID?
  private var summaries = [String: [Bool: ListSummary]]()
  func listSummary(for listID: String, includeDescendants: Bool = true) -> ListSummary {
    if summaryRevision != libraryRevision {
      summaries.removeAll()
      summaryRevision = libraryRevision
    }
    if let cached = summaries[listID]?[includeDescendants] { return cached }
    let scopeIDs: Set<String> = includeDescendants
      ? catalog.listSubtreeIDs(of: listID)
      : [listID]
    var openCount = 0
    var completedCount = 0
    var openDuration = 0
    var estimatedOpen = 0
    var unestimatedOpen = 0
    var openEffort = 0
    var completedEffort = 0
    var historicalCompletions = 0
    var derivedStart: Date?
    var derivedTarget: Date?
    var seen = Set<UUID>()

    for row in items where !row.trashed && row.canceled == nil {
      guard let cid = row.collectionID, scopeIDs.contains(cid), seen.insert(row.id).inserted else {
        continue
      }
      if let history = row.history {
        historicalCompletions += history.filter { !$0.skipped }.count
      }
      if row.completed != nil {
        completedCount += 1
        if let e = row.effort { completedEffort += e }
      } else {
        openCount += 1
        if let d = row.estimate {
          openDuration += d
          estimatedOpen += 1
        } else {
          unestimatedOpen += 1
        }
        if let e = row.effort { openEffort += e }
      }
      for d in [row.scheduledStart].compactMap({ $0 }) {
        derivedStart = derivedStart.map { min($0, d) } ?? d
      }
      if let due = row.date {
        derivedTarget = derivedTarget.map { max($0, due) } ?? due
      }
    }

    var childHealth = [String: Int]()
    for g in catalog.groups(.project) where g.id != listID && scopeIDs.contains(g.id) {
      if let h = g.planning?.health, !h.isEmpty {
        childHealth[h, default: 0] += 1
      }
      if let s = g.planning?.start {
        derivedStart = derivedStart.map { min($0, s) } ?? s
      }
      if let t = g.planning?.target {
        derivedTarget = derivedTarget.map { max($0, t) } ?? t
      }
    }

    let summary = ListSummary(
      listID: listID,
      includeDescendants: includeDescendants,
      openCount: openCount,
      completedCount: completedCount,
      openDuration: openDuration,
      estimatedOpenCount: estimatedOpen,
      unestimatedOpenCount: unestimatedOpen,
      openEffort: openEffort,
      completedEffort: completedEffort,
      historicalCompletions: historicalCompletions,
      childHealthCounts: childHealth,
      derivedStart: derivedStart,
      derivedTarget: derivedTarget
    )
    summaries[listID, default: [:]][includeDescendants] = summary
    return summary
  }
  @Published var standaloneFocus: StandaloneFocusSession? = {
    guard Storage.benchmarkRoot == nil,
      let data = UserDefaults.standard.data(forKey: "HaruStandaloneFocusSession")
    else { return nil }
    return try? JSONDecoder().decode(StandaloneFocusSession.self, from: data)
  }() {
    didSet {
      guard Storage.benchmarkRoot == nil else { return }
      scheduleStandaloneEnd()
      if let standaloneFocus, let data = try? JSONEncoder().encode(standaloneFocus) {
        UserDefaults.standard.set(data, forKey: Self.standaloneFocusKey)
      } else {
        UserDefaults.standard.removeObject(forKey: Self.standaloneFocusKey)
      }
    }
  }
  @Published var standaloneFocusHistory: [StandaloneFocusRecord] = {
    guard Storage.benchmarkRoot == nil,
      let data = UserDefaults.standard.data(forKey: "HaruStandaloneFocusHistory")
    else { return [] }
    return (try? JSONDecoder().decode([StandaloneFocusRecord].self, from: data)) ?? []
  }() {
    didSet {
      guard Storage.benchmarkRoot == nil else { return }
      if let data = try? JSONEncoder().encode(standaloneFocusHistory) {
        UserDefaults.standard.set(data, forKey: Self.standaloneFocusHistoryKey)
      }
    }
  }
  @Published var explicitSelectionMode = false
  @Published var attentionDrilldown: AttentionDrilldown? { didSet { recordsChanged() } }

  var isHistory: Bool {
    group.isEmpty && (scope == .done || scope == .canceled || scope == .habitHistory || scope == .sessionHistory)
  }

  /// Single authoritative contextual selection derived from navigation and selection state.
  /// Opened task takes precedence over any stale list selection or highlight.
  var contextualSelection: ContextualSelection {
    if let selectedHabit { return .habit(selectedHabit.id) }
    if !selecting, let id = selected, item(id) != nil {
      return .task(id)
    }
    if selecting {
      let valid = Set(selection.filter { item($0) != nil })
      if valid.count > 1 {
        return .tasks(valid)
      }
      if let only = valid.first {
        return .task(only)
      }
    }
    if graphFocus != nil || layout == .graph {
      let ids = graphSelection.filter { item($0) != nil }
      if ids.count > 1 { return .tasks(ids) }
      if let id = ids.first { return .task(id) }
      return .none
    }
    if let id = highlighted, item(id) != nil {
      return .task(id)
    }
    if let project = currentProject {
      return .project(project.id)
    }
    return .none
  }

  /// Task that would be associated with a new focus session if started now.
  /// Returns nil when no task is selected, multiple tasks are selected, or viewing a project overview.
  var prospectiveFocusTarget: UUID? {
    guard case .task(let id) = activePane.contextualSelection,
      let row = item(id), !row.trashed, row.completed == nil, row.canceled == nil
    else { return nil }
    return id
  }

  /// Persisted active task focus session (captured at session start, independent of subsequent navigation).
  private var focusLookup: (revision: UUID, id: UUID?)?
  var activeFocusTask: Todo? {
    if let focusLookup, focusLookup.revision == libraryRevision {
      return focusLookup.id.flatMap { item($0) }
    }
    let active = items.lazy
      .filter { !$0.trashed && $0.focusStart != nil && $0.completed == nil && $0.canceled == nil }
      .max { ($0.focusStart ?? .distantPast) < ($1.focusStart ?? .distantPast) }
    focusLookup = (libraryRevision, active?.id)
    return active
  }

  var hasActiveFocus: Bool {
    activeFocusTask != nil || standaloneFocus != nil
  }

  /// Start a focus session associated with the current prospective task target, or an independent session if none.
  @discardableResult func startFocus(mode: FocusTimerMode, minutes: Int, target: UUID? = nil) -> Bool {
    guard !hasActiveFocus, mode == .stopwatch || (1...120).contains(minutes) else { return false }
    if let targetID = target ?? prospectiveFocusTarget {
      guard var task = item(targetID), !task.trashed, task.completed == nil,
        task.canceled == nil, !isReadOnly(targetID) else { return false }
      if mode == .countdown {
        task.focusStart = Date()
        task.countdownMinutes = minutes
        save(task)
        return activeFocusTask?.id == targetID
      }
      standaloneFocus = nil
      if mode == .stopwatch {
        return change([task], "focus")
      } else {
        return change([task], "focus", .number(minutes))
      }
    }
    let habit = prospectiveHabit
    standaloneFocus = StandaloneFocusSession(
      habitID: habit?.id, sessionID: habit.map { _ in UUID() },
      habitDay: habit.map { _ in HabitGoal.dayKey(.now) }, start: Date(),
      mode: mode,
      minutes: mode == .stopwatch ? nil : minutes
    )
    return true
  }

  var focusPausedAt: Date? { activeFocusTask?.focusPausedAt ?? standaloneFocus?.pausedAt }

  func toggleFocusPause(at now: Date = Date()) {
    if var task = activeFocusTask, let start = task.focusStart {
      if let pause = task.focusPausedAt {
        task.focusStart = start.addingTimeInterval(max(0, now.timeIntervalSince(pause)))
        task.focusPausedAt = nil
      } else { task.focusPausedAt = now }
      save(task)
    } else if var session = standaloneFocus {
      if let pause = session.pausedAt {
        session.start.addTimeInterval(max(0, now.timeIntervalSince(pause)))
        session.pausedAt = nil
      } else { session.pausedAt = now }
      standaloneFocus = session
    }
  }

  private var independentEnd: Task<Void, Never>?
  private func scheduleStandaloneEnd() {
    independentEnd?.cancel()
    guard sourceLibrary == nil, let session = standaloneFocus, session.pausedAt == nil,
      let end = session.endDate else { return }
    independentEnd = Task { [weak self] in
      do {
        while end > Date() {
          try await Task.sleep(for: .seconds(min(30, max(0, end.timeIntervalSinceNow))))
        }
        try Task.checkCancellation()
        guard let self, self.standaloneFocus == session, self.activeFocusTask == nil else { return }
        self.finishFocus()
      } catch { return }
    }
  }

  /// Finish the currently running focus session (task-associated or independent).
  func finishFocus() {
    if let active = activeFocusTask {
      _ = change([active], "stop")
    } else if let session = standaloneFocus {
      let now = session.pausedAt ?? Date()
      let work = session.phases.filter(\.work)
      if let id = session.habitID, let key = session.sessionID, let day = session.habitDay {
        let seconds = work.isEmpty ? now.timeIntervalSince(session.start) : work.reduce(0.0) {
          $0 + max(0, min(now, $1.end).timeIntervalSince($1.start))
        }
        if seconds >= 60, !creditHabitFocus(id, day: day, session: key, minutes: Int(seconds / 60)) { return }
      }
      if work.isEmpty && now > session.start {
        standaloneFocusHistory.insert(StandaloneFocusRecord(start: session.start, end: now), at: 0)
      }
      for phase in work where phase.start < now {
        standaloneFocusHistory.insert(StandaloneFocusRecord(start: phase.start, end: min(now, phase.end)), at: 0)
      }
      standaloneFocusHistory = Array(standaloneFocusHistory.prefix(50))
      standaloneFocus = nil
    }
  }

  func openDetailsSidebar() {
    #if os(macOS)
    accessory.select(.properties, in: self)
    accessoryVisible = true
    #else
    rightSidebarVisible = true
    #endif
  }

  override func endSelection() {
    super.endSelection()
    explicitSelectionMode = false
  }

  func enterSelectionMode(selecting id: UUID? = nil) {
    explicitSelectionMode = true
    selecting = true
    if let id {
      selection.insert(id)
    }
  }

  func show(_ mode: ReviewView) {
    switch mode {
    case .board: layout = .board
    case .timeline: if supportsTimeline { layout = .timeline }
    case .matrix: layout = .matrix
    case .dependencies: layout = .graph
    case .focus: requestFocus()
    case .review:
      #if os(macOS)
        rightSidebarVisible = true
      #else
        review = mode
      #endif
    default: review = mode
    }
  }
  let composer = TaskComposerCoordinator()
  let inlineSubtaskComposer = TaskComposerCoordinator(persistDrafts: false)
  @Published var review: ReviewView?
  @Published var repeatTask: Todo?
  var earliestUpcoming: Date {
    Calendar.current.dateInterval(of: .day, for: Date())?.end ?? Date()
  }
  func showCreationNotice(taskID: UUID, destinationName: String) {
    feedback.post(
      .taskCreatedOutsideView(destination: destinationName, filtered: hasActiveFilter) { [weak self] in
        guard let self, let task = self.item(taskID) else { return }
        self.jump(task)
      })
  }
  var emptyTitle: String {
    if hasActiveFilter { return "No matching tasks" }
    if !group.isEmpty { return "No tasks in this list" }
    switch scope {
    case .inbox: return "Inbox is empty"
    case .today: return "Nothing planned for today"
    case .upcoming: return "Nothing scheduled"
    case .done: return "No completed tasks"
    case .canceled: return "No canceled tasks"
    case .trash: return "Trash is empty"
    default: return "No open tasks"
    }
  }
  var canCapture: Bool {
    scope != .trash && scope != .done && scope != .canceled
  }
  @Published var lastToggle: Todo?
  var groups: [String] { catalog.groups(.project).map(\.id) }
  @discardableResult func createProject(named name: String) -> CollectionRecord? {
    createList(named: name)
  }
  @discardableResult func createList(
    named name: String,
    parentID: String? = nil,
    icon: String? = nil,
    color: String? = nil
  ) -> CollectionRecord? {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    guard catalog.canCreateChildList(under: parentID) else {
      error = "Lists can only be nested up to 4 levels deep."
      return nil
    }
    let siblings = catalog.listChildren(of: parentID)
    let nextPos = (siblings.compactMap(\.position).max() ?? -1) + 1
    var record = CollectionRecord(kind: .project, name: trimmed, parentID: parentID)
    record.icon = icon
    record.color = color
    record.position = nextPos
    guard saveGroup(record) else { return nil }
    if let parentID {
      expandedLists.insert(parentID)
      expandAncestors(of: parentID)
    }
    return record
  }
  @discardableResult func renameProject(_ project: CollectionRecord, to name: String) -> Bool {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != project.name else { return false }
    var updated = project
    updated.name = trimmed
    return saveGroup(updated)
  }
  @discardableResult func updateListAppearance(
    _ list: CollectionRecord, icon: String?, color: String?
  ) -> Bool {
    var updated = list
    updated.icon = icon
    updated.color = color
    return saveGroup(updated)
  }
  @discardableResult func moveList(
    _ list: CollectionRecord, to parentID: String?, position: Int? = nil, siblingOrder: [String]? = nil
  ) -> Bool {
    guard catalog.canMoveList(list.id, to: parentID) else {
      error = "Cannot move list to this destination (exceeds 4-level limit or creates a cycle)."
      return false
    }
    let ok = moveCollection(list, to: parentID, position: position, siblingOrder: siblingOrder)
    if ok, let parentID {
      expandedLists.insert(parentID)
      expandAncestors(of: parentID)
    }
    return ok
  }
  @discardableResult func archiveProject(
    _ project: CollectionRecord, disposition: String = "subtree"
  ) -> Bool {
    let affected = disposition == "subtree" ? catalog.listSubtreeIDs(of: project.id) : [project.id]
    let fallbackParent = project.parentID
    guard archiveCollection(project, disposition: disposition) else { return false }
    if affected.contains(group) {
      if let fallbackParent, catalog.activeGroup(fallbackParent) != nil {
        browse(group: fallbackParent)
      } else {
        browse(.all)
      }
    }
    return true
  }
  @discardableResult func deleteProject(
    _ project: CollectionRecord, disposition: String = "subtree"
  ) -> Bool {
    let affected = disposition == "subtree" ? catalog.listSubtreeIDs(of: project.id) : [project.id]
    let fallbackParent = project.parentID
    guard trashCollection(project, disposition: disposition) else { return false }
    if affected.contains(group) {
      if let fallbackParent, catalog.activeGroup(fallbackParent) != nil {
        browse(group: fallbackParent)
      } else {
        browse(.all)
      }
    }
    return true
  }
  @Published var scheduleID: UUID?
  @Published var notificationTarget: UUID?
  func handleReminder(_ action: String, key: String, revision: Int?) {
    reload()
    if let record = catalog.activeGroup(key), record.kind == .habit {
      openHabit(record)
      return
    }
    guard let id = UUID(uuidString: key), let task = item(id), !task.trashed else { return }
    if action == "complete" || action == "snooze" {
      guard task.revision == revision, task.completed == nil, task.canceled == nil else {
        error = "This task changed since the reminder. Open it to review."
        return
      }
      if action == "complete" { toggle(task) } else { change([task], "snooze", .number(TaskReminders.snoozeMinutes)) }
      return
    }
    let url = Kind.tasks.entityURL(id, canonical: true)
    receive(url)
    if action == "reschedule" { scheduleID = id }
    notificationTarget = id
  }
  private(set) var plan = Storage.TaskPlan() {
    didSet {
      if oldValue.projectionRoots != plan.projectionRoots { hierarchyCache = nil }
      invalidateRows()
    }
  }
  private var sectionCache: (calendar: Calendar, day: Date, sections: [TaskSection])?
  private(set) var rowsRevision: UInt64 = 0
  private var hierarchyCache: (revision: UInt64, children: [String: [Todo]])?
  var boardWork: BoardWork?
  var boardCache: (grouping: String, hidden: Bool, filter: SearchFilter, value: BoardProjection)?
  private var matrixCache: (day: Date, rows: [[Todo]])?
  private var visibleCache: [Todo]?

  // The board includes closed tasks and schedules projects before filtering
  // to active lists. Only reuse the list when those differences are immaterial.
  func boardCanUseListPlan(until end: Date) -> Bool {
    guard error == nil, end == endOfDay, !isHabitScope, !isHistory, scope != .trash,
      [.all, .inbox, .today, .upcoming].contains(scope) else { return false }
    // A wider query cannot add records or change the parent tree in this case.
    if plan.order.count == items.count || plan.boardInsertions != nil { return true }
    let needsClosed = filter.grouping != "Status" && (group.isEmpty || !showCompletedInList)
    if group.isEmpty {
      guard catalog.archivedListIDs().isEmpty else { return false }
      return !needsClosed || !items.contains { !$0.trashed && ($0.completed != nil || $0.canceled != nil) }
    }
    let allowed = activeListIDs
    // An out-of-scope parent can change order or folding. Fall back to
    // scheduling when a scoped row could depend on such an ancestor.
    return !items.contains { row in
      guard !row.trashed, let id = row.collectionID, allowed.contains(id) else { return false }
      return row.parentID != nil || (needsClosed && (row.completed != nil || row.canceled != nil))
    }
  }

  func boardListRows() -> (rows: [Todo], indices: [Int]?) {
    if let additions = plan.boardInsertions, !additions.isEmpty {
      var order = [UUID]()
      order.reserveCapacity(plan.order.count + additions.count)
      var remaining = plan.order[...]
      for entry in additions {
        let count = entry.index - order.count
        order.append(contentsOf: remaining.prefix(count))
        remaining = remaining.dropFirst(count)
        order.append(entry.id)
      }
      order.append(contentsOf: remaining)
      // The scoped plan already excluded other projects. Flat rows have
      // no fold boundaries, but text, tag and attention filters still apply.
      if query.isEmpty, !filter.advanced, filter.tag == nil, attentionDrilldown == nil,
        filter.grouping != "Status", recentlyCompleted.isEmpty {
        if let snapshot = indexedSnapshot {
          return (snapshot.rows, order.compactMap { snapshot.positions[$0] })
        }
        return (orderedItems(order), nil)
      }
      var wider = plan
      wider.order = order
      return (matching(wider), nil)
    }
    // A single ungrouped list has exactly the order from matching(plan).
    if filter.grouping == nil, scope == .all || scope == .inbox,
      attentionDrilldown == nil, dropSections == nil, !currentListHasChildren,
      let cached = sectionCache, cached.calendar == Calendar.current,
      cached.day == cached.calendar.startOfDay(for: .now), cached.sections.count == 1 {
      return (cached.sections[0].rows, nil)
    }
    return (matchingRows, nil)
  }

  func matrixInsertionIndex(for movingIDs: [UUID], into targetTasks: [Todo]) -> Int {
    guard let firstID = movingIDs.first else { return targetTasks.count }
    let visibleOrder = Dictionary(uniqueKeysWithValues: visible.enumerated().map { ($1.id, $0) })
    if let firstRank = visibleOrder[firstID],
      let idx = targetTasks.firstIndex(where: { (visibleOrder[$0.id] ?? Int.max) > firstRank }) {
      return idx
    }
    return targetTasks.count
  }

  /// Matches the Rust matrix transaction (`crates/haru-storage/src/transaction.rs`):
  /// crossing the vertical axis updates `date`, crossing the horizontal axis
  /// updates `priority` and clears `pinned` when moving to lower priority.
  func projectedMatrix(_ base: [[Todo]], target: Int, ids: [UUID]) -> [[Todo]] {
    var rows = base
    guard rows.indices.contains(target) else { return rows }
    let moving = Set(ids)
    var additions = [UUID: Todo]()
    for source in rows.indices where source != target {
      for var row in rows[source] where moving.contains(row.id) {
        if source % 2 != target % 2 {
          row.taskDate = target.isMultiple(of: 2) ? TaskDate(.now) : nil
        }
        if (source < 2) != (target < 2) {
          row.priority = target < 2 ? 2 : 1
          if target >= 2 { row.pinned = false }
        }
        additions[row.id] = row
      }
      rows[source].removeAll { moving.contains($0.id) }
    }
    let orderedAdditions = ids.compactMap { additions[$0] }
    let insertAt = matrixInsertionIndex(for: ids, into: rows[target])
    rows[target].insert(contentsOf: orderedAdditions, at: min(insertAt, rows[target].count))
    return rows
  }

  /// Destination eligibility: every dragged task must currently live in a
  /// different visible quadrant. A multiselection is accepted or rejected as
  /// a unit; incompatible members are never silently filtered out.
  func canMoveToMatrix(_ ids: [UUID], to i: Int) -> Bool {
    guard !ids.isEmpty, plan.matrix.indices.contains(i) else {
      return false
    }
    let visibleIDs = Set(visible.map(\.id))
    var eligible = Set<UUID>()
    for (index, bucket) in plan.matrix.enumerated() where index != i {
      for id in bucket where visibleIDs.contains(id) { eligible.insert(id) }
    }
    return ids.allSatisfy { eligible.contains($0) }
  }

  func matrixRows(pending: [[UUID]]? = nil) -> [[Todo]] {
    let day = Calendar.current.startOfDay(for: .now)
    let reusable = pending == nil && dropSections == nil && filter.grouping != "Status" && attentionDrilldown == nil
    if reusable, let matrixCache, matrixCache.day == day { return matrixCache.rows }
    let ids = Set(visible.map(\.id))
    let rows = (pending ?? plan.matrix).map { orderedItems($0.filter(ids.contains)) }
    if reusable { matrixCache = (day, rows) }
    return rows
  }

  func releaseLayoutCaches() {
    boardWork = nil
    boardCache = nil
    matrixCache = nil
    visibleCache = nil
  }

  // Keep one inspector lookup, in library order. A source replacement in
  // another pane can change incoming links even when the selected row is unchanged.
  private var connectionLookup: (revision: UUID, id: UUID, body: String,
    targets: Set<UUID>, offsets: [Int])?

  func inspectorConnections(for row: Todo) -> [Todo] {
    let targets = Set(row.links.lazy.filter { $0.target.domain == .tasks }.map(\.target.id))
    let rows = items
    if let lookup = connectionLookup, lookup.revision == libraryRevision,
      lookup.id == row.id, lookup.targets == targets, lookup.body == row.body {
      return lookup.offsets.map { rows[$0] }
    }
    // Search the selected body once. A colon in ordinary text used to
    // trigger a URL bridge call and a full body search per library row.
    // Derive the prefix from the app URL so isolated schemes work too.
    let reference = row.referenceText
    let key = row.id.uuidString
    let prefix = String(reference.dropLast(key.count))
    var outbound = Set<UUID>()
    var rest = row.body[...]
    while let match = rest.range(of: prefix, options: .literal) {
      rest = rest[match.upperBound...]
      let candidate = String(rest.prefix(key.count))
      if let id = UUID(uuidString: candidate), candidate == id.uuidString {
        outbound.insert(id)
      }
    }
    let offsets = rows.indices.filter { index in
      let other = rows[index]
      return !other.trashed && other.id != row.id &&
        (targets.contains(other.id) || other.duplicateOf == key ||
          other.links.contains { $0.target == row.ref } ||
          outbound.contains(other.id) || other.body.range(of: reference, options: .literal) != nil)
    }
    connectionLookup = (libraryRevision, row.id, row.body, targets, offsets)
    return offsets.map { rows[$0] }
  }

  override func invalidateRows() {
    connectionLookup = nil
    preparedOrder = nil
    hierarchyCache = nil
    rowsRevision &+= 1
    if projectCache?.revision != catalogRevision { projectCache = nil }
    if propertyRecords?.revision != libraryRevision { propertyRecords = nil }
    releaseLayoutCaches()
    sectionCache = nil
    if dropSections != nil { dropSections = nil }
  }

  // A transient presentation only. Never feed unsaved rows into other writes.
  final class DropProjection: ObservableObject {
    @Published var sections: [TaskSection]?
  }
  let dropProjection = DropProjection()
  var dropSections: [TaskSection]? {
    get { dropProjection.sections }
    set { dropProjection.sections = newValue }
  }
  var sections: [TaskSection] {
    if let dropSections { return dropSections }
    // Status archiving and attention predicates have moving wall-clock cutoffs.
    guard filter.grouping != "Status", attentionDrilldown == nil else { return buildSections() }
    let calendar = Calendar.current
    let day = calendar.startOfDay(for: .now)
    if let sectionCache, sectionCache.calendar == calendar, sectionCache.day == day {
      return sectionCache.sections
    }
    let result = buildSections()
    visibleCache = nil
    sectionCache = (calendar, day, result)
    return result
  }
  private let reminders = TaskReminders()
  private var finishTimer: Task<Void, Never>?
  private func scheduleTimerEnd(_ plans: [UUID: [FocusPhase]]) {
    finishTimer?.cancel()
    guard !hasDrafts, let first = plans.compactMap({ pair -> (UUID, Date, Date)? in
      guard let start = pair.value.first?.start, let end = pair.value.last?.end else { return nil }
      return (pair.key, start, end)
    }).min(by: { $0.2 < $1.2 }) else { return }
    finishTimer = Task { [weak self] in
      do {
        while first.2 > Date() {
          try await Task.sleep(for: .seconds(min(3600, max(0, first.2.timeIntervalSinceNow))))
        }
        try Task.checkCancellation()
        guard let self, !self.hasDrafts, let row = self.item(first.0),
          row.focusStart == first.1, row.focusPausedAt == nil, row.pomodoro != nil || row.countdownMinutes != nil else { return }
        self.change([row], "stop")
      } catch { return }
    }
  }
  private var endOfDay = Date.distantPast
  private var paneUpdates: AnyCancellable?
  @Published private(set) var secondPane: TaskList?
  @Published var secondaryActive = false
  var activePane: TaskList { secondaryActive ? secondPane ?? self : self }
  var ownsKeyboard: Bool {
    if let owner = sourceLibrary as? TaskList { return owner.activePane === self }
    return activePane === self
  }

  @Published var splitRatio: Double = 0.5

  enum Beside {
    case collection(Scope, group: String = "")
    case view(ViewIdentity)
    case overview
    case task(UUID)
    case portfolio
  }

  @discardableResult func openBeside(_ destination: Beside) -> Bool {
    guard sourceLibrary == nil, secondPane == nil else { return false }
    cancelConfigurationDrag()
    let pane = TaskList(paneOf: self)
    pane.selected = nil
    pane.highlighted = nil
    switch destination {
    case let .collection(scope, group):
      guard group.isEmpty || catalog.activeGroup(group) != nil else { return false }
      pane.browse(scope, group: group)
    case .view(let identity):
      guard canUseViews else { return false }
      pane.activateView(identity)
      guard pane.activeView == identity else { return false }
    case .overview:
      guard hasProjectOverview else { return false }
      pane.openProjectOverview()
    case .task(let id):
      guard item(id)?.trashed == false else { return false }
      pane.selected = id
    case .portfolio: pane.openPortfolio()
    }
    splitRatio = 0.5
    attach(pane, active: true)
    return true
  }

  private func attach(_ pane: TaskList, active: Bool) {
    secondPane = pane
    secondaryActive = active
    paneUpdates = pane.objectWillChange.sink { [weak self] _ in
      self?.objectWillChange.send()
    }
  }

  func closePane(_ closing: TaskList) {
    guard let other = secondPane, closing === self || closing === other else { return }
    cancelConfigurationDrag()
    paneUpdates = nil
    if closing === self {
      let state = other.paneRestoration
      endSelection()
      restorePane(state)
      restoreDestination {
        sessions = other.sessions
        activeViews = other.activeViews
        temporaryOrder = other.temporaryOrder
        activeView = other.activeView
        filter = other.filter
        presentation = other.presentation
        displayedLayout = other.displayedLayout
        folded = other.folded
        foldedSections = other.foldedSections
        graphSelection = other.graphSelection
        highlighted = other.highlighted
        selecting = other.selecting
        selection = other.selection
      }
      #if os(macOS)
      workspaceCalendar.date = other.workspaceCalendar.date
      workspaceCalendar.span = other.workspaceCalendar.span
      #endif
    }
    secondaryActive = false
    secondPane = nil
  }

  #if HARU_BENCH
  func toggleSplit() {
    if let secondPane { closePane(secondPane) }
    else { attach(TaskList(paneOf: self), active: false) }
  }
  #endif

  struct SplitState: Codable, Equatable {
    let left, right: PaneRestoration
    let rightActive: Bool
    let ratio: Double
  }
  var splitState: SplitState? {
    secondPane.map { SplitState(left: paneRestoration, right: $0.paneRestoration,
      rightActive: secondaryActive, ratio: splitRatio) }
  }
  func restoreSplit(_ state: SplitState) {
    func valid(_ pane: PaneRestoration) -> Bool {
      Scope(rawValue: pane.scope) != nil &&
        (pane.group.isEmpty || catalog.activeGroup(pane.group) != nil) &&
        [pane.selected, pane.root].compactMap { $0 }.allSatisfy { item($0)?.trashed == false } &&
        (pane.habitID.map { id in catalog.groups(.habit).contains { $0.id == id } } ?? true)
    }
    guard secondPane == nil else { return }
    guard valid(state.left) else {
      if valid(state.right) { restorePane(state.right) }
      return
    }
    restorePane(state.left)
    guard valid(state.right) else { return }
    let pane = TaskList(paneOf: self)
    pane.sessions.removeAll()
    pane.restorePane(state.right)
    splitRatio = min(0.8, max(0.2, state.ratio))
    attach(pane, active: state.rightActive)
  }

  #if os(macOS)
  // A read-only projection shares the library and schedule cache without
  // taking the live split pane's mutation notification slot.
  init(projectionOf source: TaskList) {
    super.init(sharing: source, registerPane: false)
  }
  func configureProjection(scope: Scope, group: String, criteria: SearchFilter, search: String) {
    restoreDestination {
      self.scope = scope
      self.group = group
      filter = criteria
      viewSearchQuery = search
    }
  }
  #endif

  struct LegacySplit: Codable {
    let left: PaneRestoration
    let right: PaneRestoration
    let rightActive: Bool
  }

  func restoreLegacySplit(_ data: Data) {
    guard let state = try? JSONDecoder().decode(LegacySplit.self, from: data) else { return }
    restorePane(state.rightActive ? state.right : state.left)
  }

  struct PaneRestoration: Codable, Equatable {
    let scope: String
    let group: String
    let selected: UUID?
    let root: UUID?
    let view: String?
    let display: ListPresentation
    let filter: SearchFilter
    let named: String?
    let portfolio: Bool
    var habitID: String?
    var projectOverview: Bool?
    var temporaryID: UUID?
  }

  var paneRestoration: PaneRestoration {
    let temporary: UUID?
    if case .temporary(let id) = activeView { temporary = id } else { temporary = nil }
    return PaneRestoration(scope: scope.rawValue, group: group, selected: selected, root: graphFocus,
      view: selectedViewID, display: presentation,
      filter: filter, named: namedView, portfolio: layout == .projects, habitID: selectedHabit?.id,
      projectOverview: showingOverview, temporaryID: temporary)
  }

  func restorePane(_ state: PaneRestoration) {
    guard let scope = Scope(rawValue: state.scope),
      state.group.isEmpty || catalog.activeGroup(state.group) != nil else { return }
    leavingRoute()
    restoreDestination {
      displayState.overview = false
      selectedHabitID = state.habitID
      self.scope = scope
      group = state.group
      namedView = state.named == "calendar" ? nil : state.named
      displayedLayout = .list
      if canUseViews && !state.portfolio {
        let config = Configuration(criteria: normalizedCriteria(state.filter), display: state.display)
        if let id = state.temporaryID {
          let target = key(.temporary(id))
          sessions[target] = ViewSession(baseline: nil, working: config)
          if !temporaryOrder.contains(target) { temporaryOrder.append(target) }
          install(.temporary(id))
        } else {
          install(state.view.map(ViewIdentity.saved) ?? .defaultView, initial: config)
        }
      } else {
        activeView = .defaultView
        filter = state.filter
        restorePresentation(state.display)
      }
      displayState.overview = hasProjectOverview &&
        (state.projectOverview ?? (state.display.layout == TaskLayout.overview.rawValue))
      if state.portfolio { displayedLayout = .projects }
      else if state.named == "calendar" {
        displayedLayout = .calendar
        displayState.savedLayout = TaskLayout.calendar.rawValue
      }
      graphFocus = state.root.flatMap { item($0)?.trashed == false ? $0 : nil }
      graphSelection = Set([graphFocus].compactMap { $0 })
      selected = state.selected.flatMap { item($0)?.trashed == false ? $0 : nil }
    }
  }

  private init(paneOf source: TaskList) {
    super.init(sharing: source)

    restoreDestination {
      scope = source.scope
      group = source.group
      namedView = source.namedView
      filter = source.filter
      presentation = source.presentation
      displayState.overview = source.showingOverview
      displayedLayout = source.displayedLayout
      sessions = source.sessions
      activeViews = source.activeViews
      temporaryOrder = source.temporaryOrder
      activeView = source.activeView
      selected = source.selected
      graphFocus = source.graphFocus
      graphSelection = source.graphSelection
      folded = source.folded
      foldedSections = source.foldedSections
    }
  }

  private static let viewFoldsKey = "TaskViewFolds"
  private struct PersistedFold: Codable {
    var tasks: [String]
    var sections: [String]
  }
  private var shouldPersistFolds: Bool {
    Storage.benchmarkRoot == nil && !Kind.isTest
      && ProcessInfo.processInfo.environment["HARU_TEST_DIR"] == nil
  }
  private func loadPersistedFolds() {
    guard shouldPersistFolds,
      let data = UserDefaults.standard.data(forKey: Self.viewFoldsKey),
      let saved = try? JSONDecoder().decode([String: PersistedFold].self, from: data)
    else { return }
    for (key, value) in saved {
      folds[key] = (Set(value.tasks.compactMap(UUID.init(uuidString:))), Set(value.sections))
    }
  }
  private func savePersistedFolds() {
    guard shouldPersistFolds else { return }
    folds[foldKey] = (folded, foldedSections)
    var payload = [String: PersistedFold]()
    payload.reserveCapacity(folds.count)
    for (key, value) in folds where !key.contains(".temporary.") && (!value.0.isEmpty || !value.1.isEmpty) {
      payload[key] = PersistedFold(tasks: value.0.map(\.uuidString), sections: Array(value.1))
    }
    if let data = try? JSONEncoder().encode(payload) {
      UserDefaults.standard.set(data, forKey: Self.viewFoldsKey)
    }
  }

  func hasChildren(_ id: UUID) -> Bool {
    guard let counts = plan.children?[id.uuidString], counts.count == 2 else { return false }
    return counts[1] > 0
  }

  func beginInlineSubtask(for parent: Todo) {
    guard !parent.trashed, canCapture, canAddSubtask(to: parent.id) else { return }
    if selected == parent.id {
      openInlineSubtaskComposer(for: parent, surface: .detail)
      return
    }
    endSelection()
    editingRowID = nil
    setFold(parent.id, collapsed: false)
    inlineSubtaskParentID = parent.id
  }

  @discardableResult
  func commitInlineSubtask(_ title: String, under parent: Todo) -> Bool {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard canCapture, !trimmed.isEmpty, canAddSubtask(to: parent.id) else { return false }
    let ctx = TaskCreationContext(
      origin: .subtask,
      projectId: parent.collectionID,
      parentId: parent.id.uuidString
    )
    setFold(parent.id, collapsed: false)
    return createInlineTask(trimmed, context: ctx)
  }

  func toggleFold(_ id: UUID) {
    if !folded.insert(id).inserted { folded.remove(id) }
    savePersistedFolds()
  }

  func setFold(_ id: UUID, collapsed: Bool) {
    let changed = collapsed ? folded.insert(id).inserted : (folded.remove(id) != nil)
    if changed { savePersistedFolds() }
  }

  func descendantIDs(of roots: [UUID]) -> [UUID] {
    descendants(of: roots).map(\.id)
  }

  private var childrenByParent: [String: [Todo]] {
    let revision = rowsRevision
    if let hierarchyCache, hierarchyCache.revision == revision {
      return hierarchyCache.children
    }
    var children = [String: [Todo]]()
    for row in items where !row.trashed {
      if let parent = displayedParentID(of: row) {
        children[parent, default: []].append(row)
      }
    }
    hierarchyCache = (revision, children)
    return children
  }

  private func descendants(
    of roots: [UUID], include: (Todo) -> Bool = { _ in true }
  ) -> [Todo] {
    guard !roots.isEmpty else { return [] }
    let children = childrenByParent
    var seen = Set(roots)
    var stack = roots.map(\.uuidString)
    var result = [Todo]()
    while let parent = stack.popLast() {
      guard let next = children[parent] else { continue }
      for child in next where include(child) && seen.insert(child.id).inserted {
        result.append(child)
        stack.append(child.id.uuidString)
      }
    }
    return result
  }

  func expandSubtree(of id: UUID) {
    let ids = Set([id] + descendantIDs(of: [id]))
    let next = folded.subtracting(ids)
    if next != folded {
      folded = next
      savePersistedFolds()
    }
  }

  func collapseSubtree(of id: UUID) {
    let subtree = [id] + descendantIDs(of: [id])
    let parents = subtree.filter { hasChildren($0) }
    let next = folded.union(parents)
    if next != folded {
      folded = next
      savePersistedFolds()
    }
  }

  func selectSubtree(of rows: [Todo]) {
    let rootIDs = rows.map(\.id)
    guard !rootIDs.isEmpty else { return }
    let all = Set(rootIDs + descendantIDs(of: rootIDs))
    if !selecting { selecting = true }
    selection.formUnion(all)
  }

  func hasUnselectedDescendants(in rows: [Todo]) -> Bool {
    let descendants = descendantIDs(of: rows.map(\.id))
    return descendants.contains { !selection.contains($0) }
  }

  /// Returns non-trashed selected tasks in visible order first, followed by
  /// selected tasks hidden inside collapsed subtrees so bulk selection is preserved.
  func selectedTasks() -> [Todo] {
    guard !selection.isEmpty else { return [] }
    var seen = Set<UUID>()
    var result = [Todo]()
    result.reserveCapacity(selection.count)
    for row in visible where selection.contains(row.id) && seen.insert(row.id).inserted {
      result.append(row)
    }
    if seen.count < selection.count {
      for row in items where !row.trashed && selection.contains(row.id) && seen.insert(row.id).inserted {
        result.append(row)
      }
    }
    return result
  }

  func hiddenSelectionCount(visibleIDs: Set<UUID>) -> Int {
    guard !selection.isEmpty else { return 0 }
    var count = 0
    for id in selection where !visibleIDs.contains(id) {
      if let row = item(id), !row.trashed { count += 1 }
    }
    return count
  }

  override init() {
    super.init()
    observeHabitWidget()
    migrateListViews()
    loadPersistedFolds()
    restoreDestination { install(.defaultView) }
    scheduleStandaloneEnd()
  }
  override func prepareTitleEditing() {
    refreshDay()
  }
  override func recordReplaced(_ old: Todo, with new: Todo) {
    // Body-only changes cannot affect the schedule. Reminders carry their
    // revision, so refresh those even when just the title changed.
    var previous = old
    previous.revision = new.revision
    previous.body = new.body
    previous.richVersion = new.richVersion
    previous.richBlocks = new.richBlocks
    // Moving existing media through a text edit cannot change the schedule.
    if (previous.embeds ?? []).elementsEqual(new.embeds ?? [], by: { $0.id == $1.id }) {
      previous.embeds = new.embeds
    }
    previous.title = new.title
    if filter.sort != "modified" { previous.modified = new.modified }
    if previous != new || new.reminder != nil || new.snoozedUntil != nil || new.placeAlert != nil || endOfDay <= Date() {
      recordsChanged()
    }
  }
  // Restore a destination as one change. The property observers otherwise
  // schedule the whole library for intermediate scope/filter combinations.
  private let localScheduleCache = Storage.ScheduleCache()
  var scheduleCache: Storage.ScheduleCache { (sourceLibrary as? TaskList ?? self).localScheduleCache }
  private var restoringDestination = false
  private func restoreDestination(_ update: () -> Void) {
    let nested = restoringDestination
    restoringDestination = true
    update()
    restoringDestination = nested
    if !nested { recordsChanged() }
  }

  private func listQuery(_ end: Date, in incoming: Catalog? = nil) -> Storage.ScheduleQuery {
    let catalog = incoming ?? self.catalog
    let projects = incoming?.groups(.project) ?? scheduleProjects
    let includeClosedForStatus =
      (filter.grouping == "Status" && [.all, .today, .upcoming, .inbox].contains(scope))
      || (!group.isEmpty && showCompletedInList) || (layout == .timeline && timelineCompleted)
    let scopedListIDs = group.isEmpty ? nil : activeListIDs(in: catalog).sorted()
    let archivedIDs = catalog.archivedListIDs().sorted()
    var request = Storage.scheduleQuery(
      scope: group.isEmpty ? (isHabitScope || scope == .sessionHistory ? Scope.all.rawValue : scope.rawValue) : "Project", until: end,
      sequential: projects.filter { catalog.effectiveSequential(for: $0.id) }.map(\.id),
      filter: filter, workflows: workflows(in: projects, catalog: catalog), deadlineEnds: deadlineEnds(end, in: projects, catalog: catalog),
      includeClosed: includeClosedForStatus,
      collectionIDs: scopedListIDs,
      archivedCollections: archivedIDs.isEmpty ? nil : archivedIDs)
    if !includeClosedForStatus, filter.rule == nil, !isHabitScope,
      [.all, .today, .upcoming, .inbox].contains(scope), !group.isEmpty || archivedIDs.isEmpty {
      request.boardDelta = true
    }
    return request
  }

  #if os(macOS)
    var lastListScroll: ContinuousClock.Instant?
  #endif

  // The stored projection excludes prose. A changed modification date can
  // still affect Trash and modified sorting, so never reuse those plans.
  nonisolated private static func onlyTextChanged(_ rows: [Todo], in base: IndexedRows) -> Bool {
    rows.allSatisfy { row in
      guard let index = base.positions[row.id] else { return false }
      var old = base.rows[index]
      old.revision = row.revision
      old.modified = row.modified
      old.title = row.title
      old.body = row.body
      old.richVersion = row.richVersion
      old.richBlocks = row.richBlocks
      return old == row
    }
  }

  private var preparedOrder: [Todo]?

  private struct RemoteUpdate {
    let delta: Storage.Reply<Todo>
    var plans = [Data: Storage.TaskPlan]()
    var snapshot: IndexedRows?
    var ordered: [Todo]?
  }

  // Read, schedule and project in one worker trip. A full catalog reply needs
  // fresh queries on the main actor before its plans can be prepared.
  nonisolated private static func prepareUpdate(version: Int, base: IndexedRows?,
    requests: [Data], reusable: [Data: Storage.TaskPlan]) throws -> RemoteUpdate {
    let delta = try Storage.perform(
      Storage.Request(.tasks, .loadChanges(version: Int64(version))), as: Todo.self)
    var update = RemoteUpdate(delta: delta)
    guard delta.changed == true, let generation = delta.version, let rows = delta.rows else { return update }
    if let base, !reusable.isEmpty, onlyTextChanged(rows, in: base) { update.plans = reusable }
    for data in requests where update.plans[data] == nil {
      update.plans[data] = try Storage.localSchedule(data, generation: generation)
    }
    if var snapshot = base, !rows.contains(where: { $0.habitOwner != nil }),
      let first = requests.first, let plan = update.plans[first] {
      snapshot.merge(rows)
      update.snapshot = snapshot
      update.ordered = snapshot.ordered(plan.order)
    }
    return update
  }

  private var syncingRows = false
  private var syncAgain = false
  private var syncAfterDocumentWrites = false
  private var syncWaiters = [@MainActor () -> Void]()

  override func documentWritesDidDrain() {
    guard syncAfterDocumentWrites else { return }
    syncAfterDocumentWrites = false
    refreshFromSync()
  }

  // Keep the displayed rows and plan together until the new generation is ready.
  // The cloud report and Darwin notification may describe the same commit.
  func refreshFromSync(completion: (@MainActor () -> Void)? = nil) {
    if let owner = sourceLibrary as? TaskList { return owner.refreshFromSync(completion: completion) }
    if let completion { syncWaiters.append(completion) }
    if hasPendingDocumentWrites {
      syncAfterDocumentWrites = true
      return
    }
    if syncingRows { syncAgain = true; return }
    syncingRows = true
    Task(priority: .userInitiated) {
      defer {
        syncingRows = false
        if !syncAfterDocumentWrites {
          let waiters = syncWaiters
          syncWaiters.removeAll()
          for finish in waiters { finish() }
        }
      }
      do {
        repeat {
          syncAgain = false
          if hasPendingDocumentWrites {
            syncAfterDocumentWrites = true
            return
          }
          guard ready, let version = incrementalVersion,
            let end = Calendar.current.dateInterval(of: .day, for: Date())?.end
          else { reload(); break }
          let revision = libraryRevision
          let panes = [self, secondaryLibrary as? TaskList].compactMap { $0 }
          var queries = panes.map { $0.listQuery(end) }
          var requests = try queries.map { try $0.encoded() }
          var reusable = [Data: Storage.TaskPlan]()
          if scheduleGeneration == version {
            for (query, data) in zip(queries, requests)
              where query.scope != Scope.trash.rawValue && query.sort != "modified" && query.rule == nil {
              reusable[data] = scheduleCache.lookup(data, generation: version)
            }
          }
          let update = try await Task.detached(priority: .userInitiated) {
            [base = indexedSnapshot, requests, reusable] in
            try TaskList.prepareUpdate(version: version, base: base, requests: requests, reusable: reusable)
          }.value
          guard ready else { return }
          if hasPendingDocumentWrites {
            syncAfterDocumentWrites = true
            return
          }
          guard revision == libraryRevision, version == incrementalVersion else { syncAgain = true; continue }
          let delta = update.delta
          if let generation = delta.version, delta.rows != nil {
            var incoming: Catalog?
            var plans = update.plans
            if delta.changed != true {
              incoming = Catalog(records: delta.groups ?? [], paths: delta.paths ?? [:], listTree: delta.listTree)
              queries = panes.map { $0.listQuery(end, in: incoming) }
              requests = try queries.map { try $0.encoded() }
              plans = try await Task.detached(priority: .userInitiated) { [requests] in
                var results = [Data: Storage.TaskPlan]()
                for data in Set(requests) {
                  results[data] = try Storage.localSchedule(data, generation: generation)
                }
                return results
              }.value
            }
            guard ready else { return }
            if hasPendingDocumentWrites {
              syncAfterDocumentWrites = true
              return
            }
            // A local edit, a newer database generation or a changed view
            // invalidates this preparation. Start over without publishing it.
            guard revision == libraryRevision, version == incrementalVersion, Date() < end,
              panes.dropFirst().first === secondaryLibrary,
              try panes.map({ try $0.listQuery(end, in: incoming).encoded() }) == requests,
              requests.allSatisfy({ plans[$0] != nil }) else { syncAgain = true; continue }
            for (query, data) in zip(queries, requests) {
              if let plan = plans[data] {
                scheduleCache.install(plan, request: data, generation: generation, query: query)
              }
            }
          }
          // Hold the previous buffer across the setter. Its last release
          // can otherwise destroy thousands of Todo values on the UI thread.
          let retired = delta.rows != nil && items.count >= 1024 ? items : nil
          applyReload(delta, prepared: update.snapshot)
          if let retired {
            DispatchQueue.global(qos: .utility).async { withExtendedLifetime(retired) {} }
          }
          if let generation = delta.version, scheduleGeneration == generation,
            let request = requests.first, update.plans[request]?.order == plan.order {
            preparedOrder = update.ordered
          }
        } while syncAgain
        refreshDay()
      } catch { self.error = error.localizedDescription }
    }
  }

  override func recordsChanged() {
    guard !restoringDestination else { return }
    restoringDestination = true
    reconcileViews()
    restoringDestination = false
    refreshHabitWidget()
    if let graphFocus, item(graphFocus)?.trashed != false {
      self.graphFocus = nil
      graphSelection = []
    }
    guard let end = Calendar.current.dateInterval(of: .day, for: Date())?.end else { return }
    do {
      plan = try listQuery(end).run(items, generation: scheduleGeneration, cache: scheduleCache)
      endOfDay = end
      if selecting {
        reconcileSelection(visibleIDs: Set(visible.map(\.id)))
      }
      guard sourceLibrary == nil else { return }
      let dates = Dictionary(
        uniqueKeysWithValues: plan.alerts.compactMap { key, date in
          UUID(uuidString: key).map { ($0, date) }
        })
      let keys = Set(plan.alerts.keys).union(plan.places.keys)
      var revisions = keys.isEmpty ? [:] : Dictionary(
        uniqueKeysWithValues: items.compactMap { row -> (String, Int)? in
          let key = row.id.uuidString
          return keys.contains(key) ? (key, row.revision) : nil
        })
      #if HARU_LIVE_TEST || (os(iOS) && DEBUG && HARU_APP_GROUPS)
      guard ProcessInfo.processInfo.environment["HARU_LIVE_ID"] == nil else { return }
      #endif
      guard Storage.benchmarkRoot == nil else { return }
      var phases = [UUID: [FocusPhase]]()
      for row in items where !row.trashed && row.focusStart != nil && row.focusPausedAt == nil && (row.pomodoro != nil || row.countdownMinutes != nil) && row.completed == nil && row.canceled == nil {
        phases[row.id] = try FocusPhase.plan(row)
      }
      #if os(iOS)
        FocusActivity.sync(phases)
      #endif
      scheduleTimerEnd(phases)
      let habitAlerts = habitReminderDates()
      for row in catalog.groups(.habit) where habitAlerts[row.id] != nil { revisions[row.id] = row.revision }
      reminders.reconcile(
        dates, habits: habitAlerts, phases: phases, places: plan.places, revisions: revisions,
        onAuthorizationDenied: { [weak self] denied in
          self?.updateNotificationDenied(denied)
        },
        report: { [weak self] message in
          guard !FeedbackPolicy.isNotificationDenialMessage(message) else {
            self?.updateNotificationDenied(true)
            return
          }
          self?.error = message
        })
    } catch { self.error = error.localizedDescription }
  }

  func refreshNotificationAuthorization() {
    guard Bundle.main.bundleIdentifier != nil,
      ProcessInfo.processInfo.environment["HARU_TEST_DIR"] == nil
    else { return }
    Task { @MainActor [weak self] in
      let settings = await UNUserNotificationCenter.current().notificationSettings()
      self?.updateNotificationDenied(settings.authorizationStatus == .denied)
    }
  }

  func updateNotificationDenied(_ denied: Bool) {
    if denied {
      feedback.post(.notificationsDenied(feature: .focus, openSettings: Self.openNotificationSettings))
      feedback.post(.notificationsDenied(feature: .reminders, openSettings: Self.openNotificationSettings))
    } else {
      feedback.post(.notificationsAllowed(feature: .focus))
      feedback.post(.notificationsAllowed(feature: .reminders))
    }
  }

  static func openNotificationSettings() {
    #if os(macOS)
      if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
        NSWorkspace.shared.open(url)
      }
    #else
      if let url = URL(string: UIApplication.openSettingsURLString) {
        UIApplication.shared.open(url)
      }
    #endif
  }
  var visible: [Todo] {
    let groups = sections
    if groups.count == 1 { return groups[0].rows }
    // Range selection and keyboard movement follow the displayed sections,
    // deduplicating multi-tagged tasks when grouped by Tag.
    var seen = Set<UUID>()
    let reusable = dropSections == nil && filter.grouping != "Status" && attentionDrilldown == nil
    if reusable, let visibleCache { return visibleCache }
    let rows = groups.flatMap(\.rows).filter { seen.insert($0.id).inserted }
    if reusable { visibleCache = rows }
    return rows
  }
  var displayedRows: [Todo] {
    var seen = Set<UUID>()
    return sections
      .filter { !isSectionFolded($0) }
      .flatMap(\.rows)
      .filter { seen.insert($0.id).inserted }
  }
  func isSectionFolded(_ section: TaskSection) -> Bool {
    guard section.label != nil || section.day != nil else { return false }
    return query.isEmpty && foldedSections.contains(section.id)
  }
  func toggleSectionFold(_ section: TaskSection) {
    guard section.label != nil || section.day != nil else { return }
    foldedSections.formSymmetricDifference([section.id])
  }
  var matchingRows: [Todo] {
    defer { preparedOrder = nil }
    return matching(plan, ordered: preparedOrder)
  }
  private var preSearchFolded: Set<UUID>?
  private(set) var viewSearchMatchedIDs = Set<UUID>()

  var viewSearchMatchCount: Int {
    let trimmed = viewSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return displayedRows.count }
    // Force evaluation of sections/matchingRows so viewSearchMatchedIDs is fresh.
    _ = matchingRows
    return viewSearchMatchedIDs.count
  }

  private var viewSearchNavigableRows: [Todo] {
    let trimmed = viewSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    let rows = displayedRows
    guard !trimmed.isEmpty else { return rows }
    return rows.filter { viewSearchMatchedIDs.contains($0.id) }
  }

  override func openViewSearch(initialQuery: String? = nil) {
    if !viewSearchActive && preSearchFolded == nil {
      preSearchFolded = folded
    }
    super.openViewSearch(initialQuery: initialQuery)
    syncViewSearchTarget()
  }

  override func closeViewSearch() {
    if let saved = preSearchFolded {
      folded = saved
      preSearchFolded = nil
    }
    viewSearchMatchedIDs.removeAll()
    highlighted = nil
    super.closeViewSearch()
  }

  override func viewSearchQueryDidChange() {
    syncViewSearchTarget()
  }

  private func syncViewSearchTarget() {
    guard viewSearchActive else { return }
    let candidates = viewSearchNavigableRows
    if let current = highlighted, candidates.contains(where: { $0.id == current }) {
      return
    }
    highlighted = candidates.first?.id
  }

  @discardableResult
  func handleViewSearchCommand(_ action: SearchAction) -> Bool {
    switch action {
    case .next:
      let candidates = viewSearchNavigableRows
      guard !candidates.isEmpty else { return true }
      if let current = highlighted, let idx = candidates.firstIndex(where: { $0.id == current }) {
        highlighted = candidates[min(candidates.count - 1, idx + 1)].id
      } else {
        highlighted = candidates.first?.id
      }
      return true

    case .previous:
      let candidates = viewSearchNavigableRows
      guard !candidates.isEmpty else { return true }
      if let current = highlighted, let idx = candidates.firstIndex(where: { $0.id == current }) {
        highlighted = candidates[max(0, idx - 1)].id
      } else {
        highlighted = candidates.first?.id
      }
      return true

    case .submit:
      let candidates = viewSearchNavigableRows
      let target = highlighted.flatMap { id in candidates.first { $0.id == id }?.id } ?? candidates.first?.id
      guard let target else { return true }
      closeViewSearch()
      selected = target
      return true

    case .submitInSplit:
      let rows = viewSearchNavigableRows
      guard let id = rows.first(where: { $0.id == highlighted })?.id ?? rows.first?.id,
        openBeside(.task(id)) else { return false }
      closeViewSearch()
      return true

    case .dismiss:
      closeViewSearch()
      return true

    case .refocus:
      viewSearchFocusNonce &+= 1
      return true
    }
  }

  func matching(_ plan: Storage.TaskPlan, ordered prepared: [Todo]? = nil) -> [Todo] {
    if isHabitScope { return [] }
    let allowedLists = activeListIDs
    let directTag = filter.descendants == true ? nil : filter.tag
    let checkText = filter.advanced || !query.isEmpty
    let hasViewSearch = !viewSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let scoped = !group.isEmpty
    let statusGrouping = filter.grouping == "Status" && scope != .done && scope != .canceled && scope != .trash
    let drilldown = attentionDrilldown
    // Temporarily expand folded branches while searching so matching subtasks are visible.
    let folded = effectiveFolded
    let checkDepth = !isFlatSubtaskView && !folded.isEmpty && query.isEmpty && !hasViewSearch
    var hiddenBelow: Int?
    let ordered = prepared ?? orderedItems(plan.order)
    let needsFilter = checkDepth || drilldown != nil || directTag != nil || scoped || checkText || statusGrouping
    var result = ranked(!needsFilter ? ordered : ordered.filter { row in
      let depth = checkDepth ? (plan.depth[row.id.uuidString] ?? 0) : 0
      if let hiddenBelow, depth > hiddenBelow { return false }
      hiddenBelow = nil
      if let drilldown {
        guard matchesAttention(row, drilldown: drilldown) else { return false }
      }
      if let directTag, row.tagIDs?.contains(directTag) != true { return false }
      if scoped && row.collectionID.map({ allowedLists.contains($0) }) != true {
        return false
      }
      guard !checkText || matchesText(row, fields: [row.name, row.body]) else { return false }
      if statusGrouping {
        if row.canceled != nil && plan.requestedStages?.contains(stage(row).id) != true {
          return false
        }
        if let days = project(row)?.archiveDays, days > 0, let date = row.completed ?? row.canceled,
          date < (Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? date)
        {
          return false
        }
      }
      if checkDepth && folded.contains(row.id) { hiddenBelow = depth }
      return true
    })
    if hasViewSearch {
      let byID = Dictionary(uniqueKeysWithValues: result.map { ($0.id, $0) })
      var matched = Set<UUID>()
      for row in result {
        let identifier = catalog.identifier(for: row) ?? ""
        let tagNames = (row.tagIDs ?? []).map { catalog.label($0) }
        if matchesViewSearch(row, fields: [row.name, row.body, identifier] + tagNames) {
          matched.insert(row.id)
        }
      }
      viewSearchMatchedIDs = matched
      // Preserve parent chain as context without inflating match count.
      var keep = matched
      for id in matched {
        var cursor = byID[id]?.parentID.flatMap(UUID.init(uuidString:))
        var hops = 0
        while let parentID = cursor, hops < 16 {
          if !keep.insert(parentID).inserted { break }
          cursor = byID[parentID]?.parentID.flatMap(UUID.init(uuidString:))
          hops += 1
        }
      }
      result = result.filter { keep.contains($0.id) }
    } else if !viewSearchMatchedIDs.isEmpty {
      viewSearchMatchedIDs.removeAll()
    }
    // Keep recently completed tasks visible (dimmed + struck through) in active lists
    // so marking a task complete feels calm and consistent instead of abruptly vanishing.
    if filter.rule == nil && !recentlyCompleted.isEmpty && scope != .done && scope != .canceled && scope != .trash {
      let existing = Set(result.map(\.id))
      let extras = items.filter { row in
        recentlyCompleted.contains(row.id) && !existing.contains(row.id) && !row.trashed
          && row.completed != nil
          && (group.isEmpty || row.collectionID.map({ allowedLists.contains($0) }) == true)
          && matchesTag(row)
          && matchesText(row, fields: [row.name, row.body])
      }
      // A completed row leaving the active plan used to move to the end,
      // forcing every visible table cell to be replaced. Merge it back at
      // its former position without changing which tasks match the filter.
      if completionOffsets.isEmpty || extras.isEmpty {
        result.append(contentsOf: extras)
      } else {
        let orderedExtras = extras.sorted {
          (completionOffsets[$0.id] ?? .max) < (completionOffsets[$1.id] ?? .max)
        }
        var merged = [Todo]()
        merged.reserveCapacity(result.count + extras.count)
        var remaining = result[...]
        for extra in orderedExtras {
          let target = completionOffsets[extra.id] ?? .max
          let prefix = remaining.prefix(max(0, target - merged.count))
          merged.append(contentsOf: prefix)
          remaining = remaining.dropFirst(prefix.count)
          merged.append(extra)
        }
        merged.append(contentsOf: remaining)
        result = merged
      }
    }
    return result
  }
  override func route() -> () -> Void {
    { [weak self, selectedHabitID, scope, group, highlighted, layout, presentation, activeView,
       filter, graphFocus, graphSelection, canUseViews] in
      guard let self else { return }
      self.restoreDestination {
        self.displayState.overview = false
        self.selectedHabitID = selectedHabitID
        self.scope = scope
        self.group = group
        self.highlighted = highlighted
        self.displayedLayout = .list
        if canUseViews {
          self.install(activeView)
          self.displayState.overview = layout == .overview && self.hasProjectOverview
        } else {
          self.activeView = .defaultView
          self.filter = filter
          self.restorePresentation(presentation)
          self.displayedLayout = layout
        }
        self.graphFocus = graphFocus.flatMap { self.item($0)?.trashed == false ? $0 : nil }
        self.graphSelection = graphSelection
      }
    }
  }
  func matchesAttention(_ row: Todo, drilldown: AttentionDrilldown) -> Bool {
    guard !row.trashed, row.completed == nil, row.canceled == nil else { return false }
    switch drilldown {
    case .overdue:
      return row.taskDate?.overdue() == true
    case .stalled:
      let cutoff = Calendar.current.date(byAdding: .day, value: -14, to: Date()) ?? Date()
      return row.modified < cutoff
    case .blocked:
      return plan.blocked.contains(row.id)
    }
  }

  func openAttention(_ drilldown: AttentionDrilldown) {
    browse(.all)
    attentionDrilldown = drilldown
  }

  override func clearViewFilters() {
    guard !showingOverview else { return }
    if hasActiveFilter || namedView != nil { clearFilterCriteria() }
    else { clearDisplayOrder() }
  }

  override func openNamedView(_ key: String, criteria: SearchFilter) {
    browse(.all, named: key, criteria: criteria.criteriaOnly)
  }


  func browse(_ filter: Scope = .all, group: String = "", named: String? = nil,
              criteria: SearchFilter? = nil) {
    closeViewSearch()
    checkpoint()
    leavingRoute()
    selectedHabitID = nil
    savePersistedFolds()
    endSelection()
    recentlyCompleted.removeAll()
    restoreDestination {
      displayState.overview = false
      attentionDrilldown = nil
      editingRowID = nil
      inlineSubtaskParentID = nil
      highlighted = nil
      scope = filter
      self.group = group
      namedView = named
      displayedLayout = .list
      if !group.isEmpty { expandAncestors(of: group) }
      if canUseViews {
        let firstVisit = activeViews[viewKey] == nil
        install(criteria == nil ? activeViews[viewKey] ?? .defaultView : .defaultView)
        if firstVisit && criteria == nil && presentation.layout == TaskLayout.overview.rawValue && hasProjectOverview {
          displayState.overview = true
        }
        if let criteria { applySavedFilter(criteria) }
      } else {
        activeView = .defaultView
        self.filter = criteria.map(normalizedCriteria) ?? SearchFilter()
        (folded, foldedSections) = folds[foldKey] ?? ([], [])
        restorePresentation()
      }
    }
    #if os(iOS)
      // A selected task pushes a detail controller on iPhone.
      restorePlace(viewPlaceKey, rows: [])
    #else
      restorePlace(viewPlaceKey, rows: visible)
    #endif
  }
  func receive(_ url: URL) {
    if url.scheme == "haru-tasks", url.host == "habits" {
      browse(.habits)
      if let record = catalog.groups(.habit).first(where: { $0.id == url.lastPathComponent }) { openHabit(record) }
      return
    }
    if url.scheme == "haru-tasks", url.host == "today" { browse(.today); return }
    if url.scheme == "haru-tasks", url.host == "focus" { show(.focus); return }
    if url.scheme == "haru-tasks", url.host == "clip" {
      guard !Privacy.shared.locked, url.absoluteString.utf8.count <= 32768,
        let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
        let title = params.first(where: { $0.name == "title" })?.value, !title.isEmpty,
        let source = params.first(where: { $0.name == "source" })?.value,
        let link = URL(string: source), ["https","http"].contains(link.scheme), link.host != nil, link.user == nil, link.password == nil
      else { error = "Unlock Tasks and share a valid web link."; return }
      let text = params.first(where: { $0.name == "text" })?.value ?? ""
      do {
        _ = try CaptureQueue(kind: .tasks, name: "editing").save(
          CaptureDraft(body: title + "\n" + text, url: source, destination: .tasks))
        exchanging = true
      } catch { self.error = error.localizedDescription }
      return
    }
    guard let row = resolve(url) else { return }
    checkpoint()
    browse(
      row.trashed ? .trash : row.canceled != nil ? .canceled : row.completed == nil ? .all : .done,
      criteria: SearchFilter())
    displaySearchResults()
    folded.removeAll()
    foldedSections.removeAll()
    selected = row.id
  }
  func refresh() {
    if syncingRows { syncAgain = true; return }
    reload()
    refreshDay()
  }

  // Selection is local. Keep the write barrier and midnight rollover, but
  // leave external changes to notifications, activation and the refresh timer.
  func refreshAfterSelection() {
    if hasPendingDocumentWrites || Date() >= endOfDay { refresh() }
  }

  private func refreshDay() {
    refreshHabitWidget()
    if Date() >= endOfDay {
      objectWillChange.send()
      recordsChanged()
    }
  }
  func create(_ title: String = "") {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      openComposer()
      return
    }
    _ = captureTask(trimmed, parseInput: true)
  }

  func createInlineTask(_ title: String, context: TaskCreationContext? = nil) -> Bool {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard canCapture, !trimmed.isEmpty else { return false }
    return captureTask(trimmed, parseInput: false, context: context)
  }

  private func captureTask(
    _ trimmed: String, parseInput: Bool, context: TaskCreationContext? = nil
  ) -> Bool {
    let resolved = TaskComposerCoordinator.resolveContext(
      context ?? currentCreationContext(), catalog: buildCatalogSnapshot(), now: Date())
    var task = Todo(
      title: trimmed,
      taskDate: resolved.taskDate,
      estimate: resolved.estimate,
      priority: resolved.priority,
      parentID: resolved.parentId,
      section: resolved.section,
      status: resolved.statusId,
      milestoneID: resolved.milestoneId,
      revision: 1,
      collectionID: resolved.projectId,
      tagIDs: resolved.labelIds.isEmpty ? nil : resolved.labelIds
    )
    if parseInput, !trimmed.contains(where: { $0.isNewline }) {
      let options = inputOptions(references: trimmed.contains("/blocked:"))
      InputPlan.read(trimmed, .tasks, "capture", options)?.apply(to: &task)
    }
    do {
      remember(try TaskAccess.create([task]), action: "capture")
      reload()
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }
  enum RelatedCreationKind {
    case subtask, related, parent, blocked, blocking
  }
  @discardableResult func createRelatedTask(
    title rawTitle: String, from row: Todo, kind: RelatedCreationKind
  ) -> Bool {
    let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty, !row.trashed else { return false }
    guard !hasDrafts else {
      error = "Save your drafts before changing tasks."
      return false
    }
    do {
      switch kind {
      case .subtask:
        guard canAddSubtask(to: row.id) else { return false }
        let child = Todo(
          title: title, parentID: row.id.uuidString, revision: 1,
          collectionID: row.collectionID, tagIDs: row.tagIDs)
        remember(try TaskAccess.create([child]), action: "capture")
        reload()
        folded.remove(row.id)
        selected = child.id
      case .related:
        var related = Todo(
          title: title, revision: 1, collectionID: row.collectionID, tagIDs: row.tagIDs)
        related.links = [EntityLink(source: related.ref, target: row.ref, relation: .related)]
        remember(try TaskAccess.create([related]), action: "capture")
        reload()
        selected = related.id
      case .parent:
        let parent = Todo(
          title: title, revision: 1, collectionID: row.collectionID, tagIDs: row.tagIDs)
        remember(try TaskAccess.create([parent]), action: "capture")
        reload()
        if let latest = item(row.id) {
          _ = change([latest], "parent", .project(parent.id.uuidString))
        }
        selected = parent.id
      case .blocked:
        let blocked = Todo(
          title: title, dependencies: [row.id.uuidString], revision: 1,
          collectionID: row.collectionID, tagIDs: row.tagIDs)
        remember(try TaskAccess.create([blocked]), action: "capture")
        reload()
        selected = blocked.id
      case .blocking:
        let blocker = Todo(
          title: title, revision: 1, collectionID: row.collectionID, tagIDs: row.tagIDs)
        remember(try TaskAccess.create([blocker]), action: "capture")
        reload()
        if let latest = item(row.id) {
          _ = change([latest], "require", .project(blocker.id.uuidString))
        }
        selected = blocker.id
      }
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }
  func duplicate(_ row: Todo) {
    do {
      let (id, token) = try TaskAccess.duplicate(row)
      remember(token, action: "duplicate")
      reload()
      browse(group: group)
      selected = id
    } catch { self.error = error.localizedDescription }
  }
  @discardableResult func change(
    _ rows: [Todo], _ command: String, _ value: TaskValue? = nil, confirmed: Bool = false, fromDrop: Bool = false
  )
    -> Bool
  {
    guard !hasDrafts else {
      error = "Save your drafts before changing tasks."
      return false
    }
    let finishing: Bool
    if case .stage(let stage) = value {
      finishing = stage.category == "done"
    } else {
      finishing = command == "complete" || command == "toggle"
    }
    if !confirmed && finishing && confirmCompletion(rows, resolve: { [weak self] rows, all in
      guard let self else { return }
      if self.change(rows, all ? "completeAll" : command, value, confirmed: true, fromDrop: fromDrop), !fromDrop {
        for row in rows { self.recentlyCompleted.insert(row.id) }
      }
    }) { return false }
    if !confirmed && command == "trash" && confirmTrashWithSubtasks(rows, resolve: { [weak self] current, deleteAll in
      guard let self else { return }
      let rootIDs = Set(current.map(\.id))
      if deleteAll {
        let descendants = self.activeDescendants(of: current)
        if self.change(current + descendants, "trash", confirmed: true) {
          if let sel = self.selected, rootIDs.contains(sel) || descendants.contains(where: { $0.id == sel }) {
            self.selected = nil
          }
        }
      } else if self.change(current, "trashDetachingChildren", confirmed: true) {
        if let sel = self.selected, rootIDs.contains(sel) { self.selected = nil }
      }
    }) { return false }
    let completeAllCount =
      command == "completeAll"
      ? rows.filter { $0.completed == nil && $0.canceled == nil }.count + unfinishedSubtasks(of: rows).count
      : 0
    func didChange() {
      if command == "trash" || command == "trashDetachingChildren" {
        let receipt = topUndoReceipt
        feedback.post(
          .itemsTrashed(
            count: rows.count,
            singular: "task",
            plural: "tasks",
            undo: { [weak self] in
              if let receipt { self?.undo(receipt: receipt) }
            },
            receipt: receipt
          ))
      } else if command == "completeAll" && completeAllCount > 0 {
        let receipt = topUndoReceipt
        feedback.post(
          .tasksBulkCompleted(
            count: completeAllCount,
            undo: { [weak self] in
              if let receipt { self?.undo(receipt: receipt) }
            },
            receipt: receipt
          ))
      }
      let preservesSelection = [
        "stage", "priority", "deadline", "schedule", "milestone", "section",
        "require", "release", "repeat", "snooze", "focus", "stop",
      ].contains(command)
      if !preservesSelection && selecting {
        var validIDs = Set(visible.map(\.id))
        if let selectedID = selected, let selectedTask = item(selectedID) {
          validIDs.formUnion(activeDescendants(of: [selectedTask]).map(\.id))
        }
        reconcileSelection(visibleIDs: validIDs)
      }
    }
    if fromDrop {
      return submitDrop(
        action: command,
        affectedIDs: Set(rows.map(\.id)),
        write: { try TaskAccess.change(rows, command, value) }
      ) { [self] success in
        guard success else { return }
        lastToggle = nil
        if finishing || command == "completeAll" {
          for row in rows { recentlyCompleted.insert(row.id) }
        }
        didChange()
      }
    }
    do {
      remember(
        try TaskAccess.change(rows, command, value),
        action: command,
        affectedIDs: Set(rows.map(\.id))
      )
      error = nil
      lastToggle = nil
      reload()
      didChange()
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }
  func changeFromDrop(_ rows: [Todo], _ command: String, _ value: TaskValue? = nil) -> Bool {
    change(rows, command, value, fromDrop: true)
  }
  func bulkComplete(_ rows: [Todo]) {
    let active = rows.filter { $0.completed == nil && $0.canceled == nil }
    guard !active.isEmpty else { return }
    if change(active, "complete") {
      for row in active { recentlyCompleted.insert(row.id) }
      reconcileSelection(visibleIDs: Set(visible.map(\.id)))
      let receipt = topUndoReceipt
      feedback.post(
        .tasksBulkCompleted(
          count: active.count,
          undo: { [weak self] in
            if let receipt { self?.undo(receipt: receipt) }
          },
          receipt: receipt
        ))
    }
  }
  func bulkReopen(_ rows: [Todo]) {
    let closed = rows.filter { $0.completed != nil || $0.canceled != nil }
    guard !closed.isEmpty else { return }
    if change(closed, "reopen") {
      for row in closed { recentlyCompleted.remove(row.id) }
      reconcileSelection(visibleIDs: Set(visible.map(\.id)))
      let receipt = topUndoReceipt
      feedback.post(
        .tasksBulkReopened(
          count: closed.count,
          undo: { [weak self] in
            if let receipt { self?.undo(receipt: receipt) }
          },
          receipt: receipt
        ))
    }
  }
  @Published var pendingBulkPaste: HaruPastePlan?

  private func buildTransferTask(_ row: Todo, depth: Int = 0) -> HaruTransferTask {
    let children: [HaruTransferTask]
    if depth < 12 {
      children = items
        .filter { $0.parentID == row.id.uuidString && !$0.trashed }
        .map { buildTransferTask($0, depth: depth + 1) }
    } else {
      children = []
    }
    let labelNames = (row.tagIDs ?? []).compactMap { id in
      catalog.groups(.tag).first(where: { $0.id == id })?.name
    }
    return HaruTransferTask(
      localId: row.id.uuidString,
      title: row.title,
      description: row.body.isEmpty ? nil : row.body,
      priority: row.priority.map(Int64.init),
      labels: labelNames,
      taskDate: row.taskDate,
      estimate: row.estimate.map(Int64.init),
      completed: row.completed != nil,
      recurrenceRule: nil,
      checklist: [],
      children: children
    )
  }

  func copyTasks(_ rows: [Todo], projectName: String? = nil) {
    guard !rows.isEmpty else { return }
    let rowIDs = Set(rows.map { $0.id.uuidString })
    // Avoid duplicating children already selected alongside their parent
    let roots = rows.filter { row in
      guard let parent = row.parentID else { return true }
      return !rowIDs.contains(parent)
    }
    let transferTasks = roots.map { buildTransferTask($0) }
    let fragment = HaruClipboardFragment(
      kind: projectName != nil ? "task-project" : "task-selection",
      sourceApp: "tasks",
      projectName: projectName,
      tasks: transferTasks
    )
    let mdLines = rows.map { row in
      let box = row.completed != nil ? "x" : " "
      return "- [\(box)] \(row.name)"
    }
    let plain = mdLines.joined(separator: "\n")
    HaruClipboard.writeFragment(fragment, plainText: plain, markdown: plain)
    feedback.post(.linkCopied(count: rows.count))
  }

  func copyProject(_ group: CollectionRecord) {
    let projectTasks = items.filter { $0.collectionID == group.id && !$0.trashed && $0.parentID == nil }
    guard !projectTasks.isEmpty else { return }
    copyTasks(projectTasks, projectName: group.name)
  }

  @discardableResult func pasteTasks(confirmLargeBatch: Bool = false) -> Bool {
    guard !hasDrafts else {
      error = "Save your drafts before changing tasks."
      return false
    }
    // Do not silently create completed/canceled tasks inside closed views
    guard scope != .trash && scope != .done && scope != .canceled else {
      return false
    }
    let snapshot = HaruClipboard.readSnapshot(destination: .taskList)
    guard let plan = HaruClipboardPlanner.plan(snapshot),
      plan.action == "create-tasks",
      let planned = plan.tasks, !planned.isEmpty
    else { return false }

    if plan.needsConfirmation == true && !confirmLargeBatch {
      pendingBulkPaste = plan
      return false
    }
    return commitPlannedTasks(planned)
  }

  @discardableResult func confirmPendingBulkPaste() -> Bool {
    guard let plan = pendingBulkPaste, let planned = plan.tasks else { return false }
    pendingBulkPaste = nil
    return commitPlannedTasks(planned)
  }

  private func commitPlannedTasks(_ planned: [HaruPlannedTask]) -> Bool {
    let context = currentCreationContext()
    let resolved = TaskComposerCoordinator.resolveContext(
      context, catalog: buildCatalogSnapshot(), now: Date())
    let tagByName = Dictionary(
      catalog.groups(.tag).map { ($0.name.lowercased(), $0.id) },
      uniquingKeysWith: { first, _ in first }
    )
    var toCreate: [Todo] = []

    func appendTree(_ node: HaruPlannedTask, parentID: String?) {
      let trimmed = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return }
      let resolvedLabels = (node.labels ?? []).compactMap { tagByName[$0.lowercased()] }
      let mergedLabels = resolvedLabels.isEmpty ? resolved.labelIds : resolvedLabels
      var body = node.description ?? ""
      if let checklist = node.checklist, !checklist.isEmpty {
        let lines = checklist.map { "- [\($0.completed ? "x" : " ")] \($0.title)" }.joined(separator: "\n")
        body = body.isEmpty ? lines : body + "\n\n" + lines
      }
      var task = Todo(
        title: trimmed,
        body: body,
        taskDate: node.taskDate ?? (node.dueDate ?? node.scheduledDate).map {
          let day = Date(timeIntervalSinceReferenceDate: $0)
          return TaskDate(day, timed: Calendar.current.startOfDay(for: day) != day)
        } ?? resolved.taskDate,
        estimate: node.estimate.map(Int.init) ?? resolved.estimate,
        priority: node.priority.map(Int.init) ?? resolved.priority,
        parentID: parentID ?? resolved.parentId,
        section: parentID == nil ? resolved.section : nil,
        status: resolved.statusId,
        milestoneID: resolved.milestoneId,
        revision: 1,
        collectionID: resolved.projectId,
        tagIDs: mergedLabels.isEmpty ? nil : mergedLabels
      )
      if node.completed == true {
        task.completed = Date()
      }
      toCreate.append(task)
      for child in node.children ?? [] {
        appendTree(child, parentID: task.id.uuidString)
      }
    }

    for node in planned {
      appendTree(node, parentID: nil)
    }
    guard !toCreate.isEmpty else { return false }
    do {
      let token = try TaskAccess.create(toCreate)
      remember(token, action: "paste")
      reload()
      selected = toCreate.first?.id
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }

  private func copyToPasteboard(_ text: String) {
    guard !text.isEmpty else { return }
    #if os(macOS)
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    #else
      UIPasteboard.general.string = text
    #endif
  }
  func copyLinks(_ rows: [Todo]) {
    guard !rows.isEmpty else { return }
    copyToPasteboard(rows.map(\.referenceText).joined(separator: "\n"))
    feedback.post(.linkCopied(count: rows.count))
  }
  func copyTitles(_ rows: [Todo]) {
    copyToPasteboard(rows.map(\.name).joined(separator: "\n"))
  }
  func copyMarkdown(_ rows: [Todo]) {
    let lines = rows.map { row in
      let box = row.completed != nil ? "x" : " "
      return "- [\(box)] [\(row.name)](\(row.referenceText))"
    }
    copyToPasteboard(lines.joined(separator: "\n"))
  }
  func copyIdentifier(_ row: Todo, withTitle: Bool = false) {
    guard let identifier = catalog.identifier(for: row) else { return }
    copyToPasteboard(withTitle ? identifier + " " + row.name : identifier)
  }
  func copyIDs(_ rows: [Todo]) {
    copyToPasteboard(rows.map { $0.id.uuidString }.joined(separator: "\n"))
  }
  func togglePinned(_ rows: [Todo]) {
    guard !rows.isEmpty else { return }
    let targetValue = !rows.allSatisfy(\.pinned)
    change(rows, targetValue ? "pin" : "unpin")
  }
  func toggleSubscribed(_ rows: [Todo]) {
    guard !rows.isEmpty else { return }
    let targetValue = !rows.allSatisfy(\.isSubscribed)
    change(rows, targetValue ? "subscribe" : "unsubscribe")
  }
  @discardableResult func addComment(_ rawBody: String, to row: Todo, files: [String: Data] = [:], media: DraftMedia? = nil) -> Bool {
    let trimmed = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !isReadOnly(row.id), !trimmed.isEmpty || !files.isEmpty, var updated = item(row.id), !updated.trashed else { return false }
    var list = updated.comments ?? []
    var ids = [String]()
    var placements = media?.placements
    do {
      for (name, data) in files.sorted(by: { $0.key < $1.key }) {
        let pending = media?.records[name]
        var record = try stageAttachment(data, named: pending?.name ?? name, for: row.id)
        record.displayFraction = pending?.displayFraction
        if let pending {
          placements = placements?.map { $0.id == pending.id ? DocumentEmbed(offset: $0.offset, id: record.id) : $0 }
        }
        var map = updated.attachments ?? [:]
        map[record.id] = record
        updated.attachments = map
        ids.append(record.id)
      }
    } catch {
      self.error = error.localizedDescription
      return false
    }
    let document = RichDocument(body: media == nil ? trimmed : rawBody, runs: media?.runs, embeds: placements ?? [])
    list.append(TaskComment(runs: document.runs, attachmentIDs: ids.isEmpty ? nil : ids,
      embeds: document.embeds.isEmpty ? nil : document.embeds, body: document.body, at: Date()))
    updated.comments = list
    save(updated)
    return true
  }
  func deleteComment(_ commentID: String, from row: Todo) {
    guard !isReadOnly(row.id), var updated = item(row.id), !updated.trashed else { return }
    var list = updated.comments ?? []
    let removed = list.first { $0.id == commentID }?.attachmentIDs ?? []
    list.removeAll { $0.id == commentID }
    updated.comments = list.isEmpty ? nil : list
    for id in removed where !updated.embeddedAttachmentIDs.contains(id) { updated.attachments?[id] = nil }
    save(updated)
  }
  func setReminder(_ rows: [Todo], to date: Date?) {
    let defaultEarlyAlert = UserDefaults.standard.integer(forKey: "taskDefaultEarlyAlert")
    for row in rows {
      guard var updated = item(row.id) else { continue }
      updated.reminder = date
      if date == nil {
        updated.alertMinutes = nil
        updated.snoozedUntil = nil
      } else if updated.alertMinutes == nil, defaultEarlyAlert > 0 {
        updated.alertMinutes = [defaultEarlyAlert]
      }
      save(updated)
    }
  }
  func linkedNotes(for row: Todo) -> [EntityRef] {
    row.links.filter { $0.target.domain == .notes }.map(\.target)
  }
  func openNoteInNotes(_ ref: EntityRef) {
    #if os(macOS)
      follow(ref)
    #else
      UIApplication.shared.open(ref.domain.entityURL(ref.id))
    #endif
  }
  func openNewDocumentInNotes(for row: Todo) {
    var components = URLComponents()
    components.scheme = Kind.notes.scheme
    components.host = "new"
    components.queryItems = [
      URLQueryItem(name: "title", value: row.name),
      URLQueryItem(name: "task", value: row.id.uuidString),
    ]
    guard let url = components.url else { return }
    #if os(macOS)
      guard let app = Kind.notes.application else {
        error = "Haru Notes is unavailable."
        return
      }
      NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init()) {
        _, failure in
        if let failure { DispatchQueue.main.async { self.error = failure.localizedDescription } }
      }
    #else
      UIApplication.shared.open(url)
    #endif
  }
  func duplicateSelected(_ rows: [Todo]) {
    for row in rows {
      _ = try? TaskAccess.duplicate(row)
    }
    reload()
  }
  func toggle(_ row: Todo) {
    if row.canceled != nil {
      change([row], "reopen")
      return
    }
    let wasOpen = row.completed == nil
    let position = wasOpen && layout == .list && query.isEmpty
      ? matchingRows.firstIndex(where: { $0.id == row.id }) : nil
    if change([row], "toggle") {
      if wasOpen {
        completionOffsets[row.id] = position
        recentlyCompleted.insert(row.id)
      } else {
        completionOffsets[row.id] = nil
        recentlyCompleted.remove(row.id)
      }
      lastToggle = row
      if !wasOpen,
        let parentID = row.parentID.flatMap(UUID.init(uuidString:)),
        let parent = item(parentID), !parent.trashed, parent.completed != nil
      {
        feedback.present(FeedbackItem(
          dedupeKey: "tasks.reopenParent.\(parent.id.uuidString)",
          presentation: .toast, severity: .neutral, lifetime: .undoable,
          symbol: "arrow.uturn.backward.circle",
          title: String(localized: "Reopened “\(row.name)”"),
          detail: String(localized: "Parent “\(parent.name)” is still completed."),
          action: FeedbackAction(title: String(localized: "Reopen parent")) { [weak self] in
            guard let self, let latestParent = self.item(parent.id),
              !latestParent.trashed, latestParent.completed != nil
            else { return }
            _ = self.change([latestParent], "reopen")
          }
        ))
      }
    }
  }
  var showsTaskDetail: Bool {
    selectedHabit == nil && item(selected) != nil && !selecting
  }

  struct TaskNavigationAvailability {
    var previous: UUID?
    var next: UUID?
    var canGoPrevious: Bool { previous != nil }
    var canGoNext: Bool { next != nil }
  }

  var taskNavigation: TaskNavigationAvailability {
    let rows = visible
    guard let selected else { return .init(previous: rows.last?.id, next: rows.first?.id) }
    guard let index = rows.firstIndex(where: { $0.id == selected }) else { return .init() }
    return .init(previous: index > 0 ? rows[index - 1].id : nil,
                 next: index + 1 < rows.count ? rows[index + 1].id : nil)
  }

  func navigate(_ direction: Int) {
    let destinations = taskNavigation
    if let id = direction < 0 ? destinations.previous : destinations.next { selected = id }
  }

  func move(_ row: Todo, _ direction: Int) {
    let siblings = visible.filter { $0.parentID == row.parentID }
    guard let i = siblings.firstIndex(where: { $0.id == row.id }),
      siblings.indices.contains(i + direction)
    else { return }
    _ = reorderTasks([row], relativeTo: siblings[i + direction], after: direction > 0)
  }
  func undoToggle() {
    guard lastToggle != nil, actionName == "toggle", !redoing else { return }
    reverseChange()
    if redoing { lastToggle = nil }
  }
  func trash(_ row: Todo) {
    if row.trashed {
      restoreFromTrash([row])
      selected = nil
    } else if change([row], "trash") {
      if selected == row.id { selected = nil }
    }
  }
}
typealias AppModel = TaskList
typealias Row = Todo
