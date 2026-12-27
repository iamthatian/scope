import SwiftUI

enum Scope: String, CaseIterable {
  case all = "All"
  case inbox = "Inbox"
  case today = "Today"
  case upcoming = "Upcoming"
  case anytime = "Anytime"
  case waiting = "Waiting"
  case someday = "Someday"
  case canceled = "Canceled"
  case done = "Done"
  case trash = "Trash"
}
@MainActor final class TaskList: Library<Todo> {
  let githubWatcher = GitHubWatcher()
  @Published var scope = Scope.all { didSet { recordsChanged() } }
  @Published var group = "" { didSet { recordsChanged() } }
  @Published var repeatProject: CollectionRecord?
  var currentProject: CollectionRecord? {
    catalog.records.first { $0.kind == .project && $0.id == group }
  }
  func projectAction(_ group: CollectionRecord, copy: Bool) {
    guard !hasDrafts else {
      error = "Save drafts first."
      return
    }
    do {
      var request = try Storage.Request(.tasks, "project")
      request.projectID = group.id
      request.revision = group.revision
      request.now = Date()
      request.command = copy ? "duplicate" : "advance"
      if copy {
        request.name = group.name + " copy"
        request.destination = "group:" + UUID().uuidString
        request.copies = Dictionary(
          uniqueKeysWithValues: items.filter { $0.collectionID == group.id }.map {
            ($0.id.uuidString, UUID().uuidString)
          })
      }
      _ = try Storage.perform(request, as: Todo.self)
      notify_post(Kind.tasks.scheme + ".changed")
      reload()
      browse(group: request.destination ?? group.id)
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
      var req = try Storage.Request(.tasks, "project")
      req.projectID = id
      req.revision = revision
      req.now = Date()
      req.command = saving ? "saveTemplate" : "instantiate"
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
  @Published var folded = Set<UUID>()
  @Published var highlighted: UUID?
  @Published var panel: TaskPanel?
  @Published var overview: CollectionRecord?
  var workflows: [String: [Stage]] {
    var result = ["": Stage.standard]
    for project in catalog.groups(.project) { result[project.id] = project.planning?.stages }
    return result
  }
  func deadlineEnds(_ dayEnd: Date) -> [String: Date] {
    guard scope == .today else { return [:] }
    var result = [String: Date]()
    for project in catalog.groups(.project) {
      if let days = project.planning?.deadlineLead, (1...7).contains(days) {
        result[project.id] = Calendar.current.date(byAdding: .day, value: days, to: dayEnd)
      }
    }
    return result
  }
  func project(_ row: Todo) -> ProjectPlan? {
    catalog.records.first { $0.id == row.collectionID }?.planning
  }
  func stage(_ row: Todo) -> Stage {
    let key = plan.stages?[row.id.uuidString] ?? "ready"
    return (project(row)?.stages ?? Stage.standard).first { $0.id == key }
      ?? Stage(id: key, name: key, category: "started")
  }
  func jump(_ row: Todo) {
    folded.removeAll()
    receive(URL(string: "haru-tasks://task/" + row.id.uuidString)!)

  }
  func applyView(_ criteria: SearchFilter) {
    browse(group: criteria.collection ?? "")
    filter = criteria
    if criteria.layout == "Board" { review = .board }
  }
  func restructure(_ row: Todo, _ command: String, target: Todo? = nil) -> Bool {
    guard !hasDrafts else {
      error = "Save drafts first."
      return false
    }
    do {
      var request = try Storage.Request(.tasks, "restructure")
      request.id = row.id
      request.revision = row.revision
      request.command = command
      request.destination = target?.id.uuidString
      request.targetRevision = target?.revision
      request.now = Date()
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
  @Published var review: ReviewView?
  @Published var repeatTask: Todo?
  @Published var captureCaret: Int?
  @Published var ignoredInput: [Int] = []
  @Published var capture = "" {
    didSet {
      if !capture.hasPrefix(oldValue) { ignoredInput = [] }
      if capture.isEmpty { captureCaret = nil }
    }
  }
  @Published var upcomingDate: Date?
  var earliestUpcoming: Date {
    Calendar.current.dateInterval(of: .day, for: Date())?.end ?? Date()
  }
  var captureDate: Date {
    max(upcomingDate ?? earliestUpcoming, earliestUpcoming)
  }
  var emptyTitle: String {
    if filter != SearchFilter() { return "No matching tasks" }
    if !group.isEmpty { return "No tasks in this project" }
    switch scope {
    case .inbox: return "Inbox is empty"
    case .today: return "Nothing planned for today"
    case .upcoming: return "Nothing scheduled"
    case .waiting: return "No waiting tasks"
    case .someday: return "Nothing saved for later"
    case .done: return "No completed tasks"
    case .canceled: return "No canceled tasks"
    case .trash: return "Trash is empty"
    default: return "No open tasks"
    }
  }
  var canCapture: Bool {
    !selecting && scope != .trash && scope != .done && scope != .canceled
  }
  @Published var proposed = [String]()
  @Published var proposing = false
  @Published var subtaskParent: UUID?
  @Published var subtaskTitle = ""
  @Published var lastToggle: Todo?
  @Published var captureRequest = 0
  var groups: [String] { catalog.groups(.project).map(\.id) }
  @Published var scheduleID: UUID?
  @Published var notificationTarget: UUID?
  func handleReminder(_ action: String, key: String, revision: Int?) {
    reload()
    guard let id = UUID(uuidString: key), let task = item(id), !task.trashed else { return }
    if action == "complete" || action == "snooze" {
      guard task.revision == revision, task.completed == nil, task.canceled == nil else {
        error = "This task changed since the reminder. Open it to review."
        return
      }
      if action == "complete" { toggle(task) } else { change([task], "snooze", .number(TaskReminders.snoozeMinutes)) }
      return
    }
    guard let url = URL(string: "haru-tasks://task/" + id.uuidString) else { return }
    receive(url)
    if action == "reschedule" { scheduleID = id }
    notificationTarget = id
  }
  @Published var area: String?
  private(set) var plan = Storage.TaskPlan()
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
          row.focusStart == first.1, row.pomodoro != nil else { return }
        self.change([row], "stop")
      } catch { return }
    }
  }
  private var endOfDay = Date.distantPast
  override init() {
    super.init()
    recordsChanged()
  }
  override func recordReplaced(_ old: Todo, with new: Todo) {
    // Body-only changes cannot affect the schedule. Reminders carry their
    // revision, so refresh those even when just the title changed.
    var previous = old
    previous.revision = new.revision
    previous.body = new.body
    previous.title = new.title
    if filter.sort != "modified" { previous.modified = new.modified }
    if previous != new || new.reminder != nil || new.snoozedUntil != nil || new.placeAlert != nil || endOfDay <= Date() {
      recordsChanged()
    }
  }
  override func recordsChanged() {
    guard let end = Calendar.current.dateInterval(of: .day, for: Date())?.end else { return }
    do {
      plan = try Storage.schedule(
        items, scope: group.isEmpty ? scope.rawValue : "Project", until: end,
        sequential: catalog.groups(.project).filter { $0.sequential == true }.map(\.id),
        filter: filter, workflows: workflows, deadlineEnds: deadlineEnds(end), generation: loadingGeneration)
      endOfDay = end
      let dates = Dictionary(
        uniqueKeysWithValues: plan.alerts.compactMap { key, date in
          UUID(uuidString: key).map { ($0, date) }
        })
      let keys = Set(plan.alerts.keys).union(plan.places.keys)
      let revisions = keys.isEmpty ? [:] : Dictionary(
        uniqueKeysWithValues: items.compactMap { row -> (String, Int)? in
          let key = row.id.uuidString
          return keys.contains(key) ? (key, row.revision) : nil
        })
      #if HARU_LIVE_TEST || (os(iOS) && DEBUG && HARU_APP_GROUPS)
      guard ProcessInfo.processInfo.environment["HARU_LIVE_ID"] == nil else { return }
      #endif
      guard Storage.benchmarkRoot == nil else { return }
      var phases = [UUID: [FocusPhase]]()
      for row in items where !row.trashed && row.focusStart != nil && row.pomodoro != nil && row.completed == nil && row.canceled == nil {
        phases[row.id] = try FocusPhase.plan(row)
      }
      #if os(iOS)
        FocusActivity.sync(phases)
      #endif
      scheduleTimerEnd(phases)
      reminders.reconcile(dates, phases: phases, places: plan.places, revisions: revisions) { [weak self] in
        self?.error = $0
      }
    } catch { self.error = error.localizedDescription }
  }
  var visible: [Todo] {
    // Range selection and keyboard movement follow the displayed day sections.
    sections.flatMap(\.rows)
  }
  var matchingRows: [Todo] { matching(plan) }
  func matching(_ plan: Storage.TaskPlan) -> [Todo] {
    let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    var hiddenBelow: Int?
    return ranked(plan.order.compactMap { byID[$0] }.filter { row in
      let depth = plan.depth[row.id.uuidString] ?? 0
      if let hiddenBelow, depth > hiddenBelow { return false }
      hiddenBelow = nil
      guard matchesTag(row) else { return false }
      if let area,
        !catalog.records.contains(where: { $0.id == row.collectionID && $0.parentID == area })
      {
        return false
      }
      if !group.isEmpty && row.collectionID != group { return false }
      guard matchesText(row, fields: [row.name, row.body]) else { return false }
      if folded.contains(row.id), query.isEmpty { hiddenBelow = depth }
      return true
    })
  }
  override func route() -> () -> Void {
    { [weak self, scope, group, area, folded, highlighted, upcomingDate] in
      self?.scope = scope
      self?.group = group
      self?.area = area
      self?.folded = folded
      self?.highlighted = highlighted
      self?.upcomingDate = upcomingDate
    }
  }
  func browse(_ filter: Scope = .all, group: String = "") {
    checkpoint()
    endSelection()
    highlighted = nil
    upcomingDate = nil
    area = nil
    scope = filter
    self.group = group
    self.filter = SearchFilter(tag: tagFilter)
    selected = nil
  }
  func receive(_ url: URL) {
    if url.scheme == "haru-tasks", url.host == "today" { browse(.today); return }
    if url.scheme == "haru-tasks", url.host == "focus" { review = .focus; return }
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
    filter = SearchFilter()
    browse(
      row.trashed ? .trash : row.canceled != nil ? .canceled : row.completed == nil ? .all : .done)
    selected = row.id
  }
  func refresh() {
    reload()
    if Date() >= endOfDay {
      objectWillChange.send()
      recordsChanged()
    }
  }
  func create(_ title: String = "") {
    guard !title.isEmpty else {
      endSelection()
      if !canCapture { browse(.inbox) }
      captureRequest += 1
      return
    }
    if title.contains(where: { $0.isNewline }) {
      do {
        proposed = try TaskAccess.titles(title)
        if proposed.count > 1 {
          proposing = true
          return
        }
      } catch {
        self.error = error.localizedDescription
        return
      }
    }
    captureRows([title])
  }
  func captureRows(_ titles: [String]) {
    guard !titles.isEmpty else { return }
    let planned =
      scope == .today
      ? Date()
      : scope == .upcoming ? captureDate : nil
    let defaults = UserDefaults.standard
    let priority = defaults.integer(forKey: "taskDefaultPriority")
    let duration = defaults.integer(forKey: "taskDefaultDuration")
    let options = inputOptions(references: titles.contains { $0.contains("/blocked:") })
    let rows = titles.map { title in
      var task = Todo(
        title: title, planned: planned, duration: duration > 0 ? duration : nil,
        priority: (1...3).contains(priority) ? priority : nil, waiting: scope == .waiting ? true : nil,
        someday: scope == .someday ? true : nil, revision: 1,
        collectionID: group.isEmpty ? nil : group, tagIDs: tagFilter.map { [$0] })
      if !title.contains(where: { $0.isNewline }) {
        InputPlan.read(title, .tasks, "capture", options, dismissed: ignoredInput)?.apply(to: &task)
      }
      return task
    }
    do {
      remember(try TaskAccess.create(rows), action: "capture")
      if scope == .done || scope == .canceled || scope == .trash || area != nil { browse() }
      self.filter = SearchFilter(tag: tagFilter)
      reload()
      capture = ""
      selected = nil
      captureRequest += 1
    } catch { self.error = error.localizedDescription }
  }
  func addSubtask() {
    let title = subtaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty, let parent = item(subtaskParent), !parent.trashed else { return }
    let child = Todo(
      title: title, parentID: parent.id.uuidString, revision: 1, collectionID: parent.collectionID,
      tagIDs: parent.tagIDs)
    do {
      remember(try TaskAccess.create([child]), action: "capture")
      reload()
      subtaskParent = nil
      subtaskTitle = ""
      folded.remove(parent.id)
      selected = child.id
    } catch { self.error = error.localizedDescription }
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
  @discardableResult func change(_ rows: [Todo], _ command: String, _ value: TaskValue? = nil)
    -> Bool
  {
    guard !hasDrafts else {
      error = "Save your drafts before changing tasks."
      return false
    }
    do {
      remember(try TaskAccess.change(rows, command, value), action: command)
      error = nil
      lastToggle = nil
      reload()
      endSelection()
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }
  func toggle(_ row: Todo) {
    if row.canceled != nil {
      change([row], "restore")
      return
    }
    if change([row], "toggle") {
      lastToggle = row
      selected = nil
    }
  }
  func navigate(_ direction: Int) {
    let list = visible
    guard !list.isEmpty else { return }
    let i = list.firstIndex(where: { $0.id == selected }) ?? (direction > 0 ? -1 : list.count)
    selected = list[min(list.count - 1, max(0, i + direction))].id
  }
  func move(_ row: Todo, _ direction: Int) {
    var siblings = visible.filter { $0.parentID == row.parentID }
    guard let i = siblings.firstIndex(where: { $0.id == row.id }),
      siblings.indices.contains(i + direction)
    else { return }
    siblings.swapAt(i, i + direction)
    change(siblings, group.isEmpty ? "rank" : "position")
  }
  func undoToggle() {
    guard lastToggle != nil, actionName == "toggle", !redoing else { return }
    reverseChange()
    if redoing { lastToggle = nil }
  }
  func trash(_ row: Todo) {
    if row.trashed { organize([row], "restore") } else { change([row], "trash") }
    selected = nil
  }
}
typealias AppModel = TaskList
typealias Row = Todo
