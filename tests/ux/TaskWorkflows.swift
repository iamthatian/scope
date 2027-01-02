import AppKit
import WebKit
import CryptoKit
import AVFoundation

@MainActor private final class WorkflowBoard: BoardOperations {
  let w: TaskList
  var projection: BoardProjection

  init(_ w: TaskList) throws {
    self.w = w
    projection = try w.boardProjection()
  }

  func load() {
    if let next = try? w.boardProjection() { projection = next }
  }
}

@main struct TaskWorkflows {
  @MainActor static func main() async throws {
    precondition(
      ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-workflows.")
        == true)
    _ = NSApplication.shared
    let env = ProcessInfo.processInfo.environment
    if env["HARU_SCHEDULE_ONLY"] == "1" {
      checkScheduleLayout()
      try scheduleTests()
      try checkTaskSnapshots()
      return
    }
    if let size = env["HARU_FIRST_ONLY"].flatMap(Int.init) {
      precondition([100,5000].contains(size))
      let start = ProcessInfo.processInfo.systemUptime
      if env["HARU_COLD_CONTROL"] == "1" { InlineRenderer.shared.prepareForEditing() }
      print(String(format:"startup=%.1fms",(ProcessInfo.processInfo.systemUptime-start)*1000))
      let editor = NativeTextSystem.makeEditor()
      editor.baseFont = NSFont.systemFont(ofSize:16)
      editor.isRichText = true
      editor.allowsUndo = true
      let window = NSWindow(contentRect:NSRect(x:-3000,y:100,width:560,height:410),
        styleMask:.borderless,backing:.buffered,defer:false)
      window.contentView = editor
      precondition(window.makeFirstResponder(editor))
      editor.undoManager?.groupsByEvent = false
      editor.loadRich("", runs:[], embeds:[])
      try await benchmarkPaste(editor,window,sizes:[size]) { source in
        let item = NSPasteboardItem()
        item.setString(source,forType:.string)
        editor.undoManager?.beginUndoGrouping()
        editor.pasteText(source,from:item)
        editor.undoManager?.endUndoGrouping()
      }
      return
    }
    if ProcessInfo.processInfo.environment["HARU_HABITS_ONLY"] == "1" {
      try await habitTests()
      return
    }
    if ProcessInfo.processInfo.environment["HARU_TASKS_ONLY"] != "1" {
      try await checkDocumentEditing()
    }
    if ProcessInfo.processInfo.environment["HARU_EDITOR_ONLY"] == "1" { return }
    try checkTaskSnapshots()
    checkScheduleLayout()
    checkTooltipContent()
    checkLinks()
    let privateIssue = GitHubReference("https://github.com/Example/Project/issues/12")!
    let authenticated = try privateIssue.request(token: "disposable-test-token")
    precondition(
      authenticated.value(forHTTPHeaderField: "Authorization") == "Bearer disposable-test-token")
    precondition(privateIssue.repository == "example/project")
    precondition((try? privateIssue.request(token: "invalid\nheader")) == nil)
    let anonymous = try privateIssue.request(token: nil)
    precondition(anonymous.value(forHTTPHeaderField: "Authorization") == nil)
    let w = TaskList()
    checkDescriptionHeight(w)
    func check(_ truth: Bool, _ description: String) {
      precondition(truth, description + " " + (w.error ?? ""))
    }
    do {
      let local = ViewPreferencesStore(domain: "test.layout")
      let peer = ViewPreferencesStore(domain: "test.layout")
      let key = UUID().uuidString
      local.write("List", to: key)
      local.write("Matrix", to: key, afterUpdate: true)
      local.write("Board", to: key, afterUpdate: true)
      check(peer.read(key) == "Board", "Pane sees newest layout immediately")
      peer.reset(key)
      check(local.read(key) as String? == nil, "Reset clears queued preferences")
      local.write("Board", to: key, afterUpdate: true)
      peer.write("Matrix", to: key)
      let resetKey = key + ".reset"
      local.write("Board", to: resetKey, afterUpdate: true)
      peer.reset(resetKey)
      await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
      }
      check(peer.read(key) == "Matrix", "Queued layout cannot overwrite newer settings")
      check(peer.read(resetKey) as String? == nil, "Queued layout cannot undo reset")
      peer.reset(key)
    }
    var plan = ProjectPlan()
    plan.milestones = [Milestone(name: "First proofs", target: Date())]
    plan.stages.insert(Stage(name: "Proofreading", category: "started", color: "purple"), at: 3)
    plan.rules = [StageRule(stage: plan.stages[3].id, action: "duration", amount: 40)]
    plan.readyOnUnblock = true
    plan.startFocus = true
    plan.deadlineLead = 3
    plan.summary = "Prepare the winter collection for the print shop."
    let p = CollectionRecord(kind: .project, planning: plan, name: "Winter collection")
    check(ProjectPortfolio.isProject(p), "Milestone-only project")
    check(!ProjectPortfolio.isProject(CollectionRecord(kind: .project, planning: ProjectPlan(), name: "List")),
      "Ordinary lists stay out of Projects")
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let firstDay = calendar.date(from: DateComponents(year: 2026, month: 3, day: 7))!
    let axis = ScheduleAxis(calendar: calendar, origin: firstDay, unit: 100)
    check(axis.day(2).timeIntervalSince(firstDay) == 47 * 3600 && axis.index(axis.day(2)) == 2,
      "Calendar days across daylight saving")
    check(axis.date(250) == axis.day(2) && axis.date(700) == axis.day(7), "Schedule hit testing")
    check(w.saveGroup(p), "Save project")
    check(p.created != nil && w.catalog.anyGroup(p.id)?.created == p.created, "Persist project creation")
    var legacy = p
    legacy.created = nil
    let legacyData = try JSONEncoder().encode(legacy)
    let decoded = try JSONDecoder().decode(CollectionRecord.self, from: legacyData)
    check(decoded.created == nil, "Legacy collections retain unknown creation dates")
    w.browse(group: p.id)
    let root = Todo(
      title: "Review print proofs",
      body: "Call the printer\n- [ ] Check margins\n- [x] Check stock\n- [ ] Confirm sizes",
      estimate: 30, priority: 3, effort: 3, milestoneID: plan.milestones[0].id, autoFinish: true,
      revision: 1, collectionID: p.id)
    let waiting = Todo(
      title: "Send files to the print shop", dependencies: [root.id.uuidString], status: "backlog",
      revision: 1, collectionID: p.id)
    let alert = Date(timeIntervalSinceReferenceDate: 999999999)
    let extra = Todo(title: "Buy envelopes", estimate: 10, reminder: alert, alertMinutes: [5, 60], revision: 1, collectionID: p.id)
    _ = try TaskAccess.create([root, waiting, extra])
    w.reload()
    check(w.visible.count == 3 && w.plan.blocked.contains(waiting.id), "Load tasks")
    do {
      let board = try WorkflowBoard(w)
      let readyID = "ready"
      let ready = board.projection.cards[readyID] ?? []
      precondition(ready.contains { $0.id == root.id } && ready.contains { $0.id == extra.id },
        "Board place has ready cards: \(ready.map(\.id))")
      let expectedIndex = ready.firstIndex { $0.id == extra.id }!
      let destination = TaskDropDestination(
        containerID: readyID, parentID: nil, beforeID: extra.id,
        afterID: expectedIndex > 0 ? ready[expectedIndex - 1].id : nil, depth: 0)
      let column = TaskBoardColumn(id: readyID, title: "Todo",
        stage: plan.stages.first { $0.id == readyID }!)
      let backlog = w.item(waiting.id)!
      precondition(board.commitBoardDrop([backlog.referenceText], to: destination, column: column),
        w.error ?? "Cross-column board drop rejected")
      let optimistic = board.projection.cards[readyID]?.map(\.id) ?? []
      precondition(optimistic.firstIndex(of: waiting.id) == expectedIndex,
        "Optimistic insertion keeps destination rank")
      let deadline = Date().addingTimeInterval(5)
      while w.item(waiting.id)?.status != readyID {
        try await Task.sleep(for: .milliseconds(5))
        precondition(Date() < deadline, w.error ?? "Cross-column board move timed out")
      }
      w.reload()
      let persisted = try w.boardProjection().cards[readyID]?.map(\.id) ?? []
      precondition(persisted.contains(waiting.id), "Persisted cross-column card stays in destination")
      precondition(persisted.firstIndex(of: waiting.id)! < persisted.firstIndex(of: extra.id)!,
        "Cross-column board move keeps the indicated insertion position")
      w.reverseChange()
      let undoDeadline = Date().addingTimeInterval(5)
      while w.item(waiting.id)?.status == readyID {
        try await Task.sleep(for: .milliseconds(5))
        precondition(Date() < undoDeadline, w.error ?? "Cross-column board undo timed out")
      }
      w.reload()
    }
    let dayEnd = Calendar.current.dateInterval(of: .day, for: Date())!.end
    check(w.boardCanUseListPlan(until: dayEnd), "Open project can reuse its List schedule")
    check(!w.boardCanUseListPlan(until: dayEnd.addingTimeInterval(86400)), "Never reuse yesterday's plan")
    do {
      let sample = TaskList()
      sample.browse(.all)
      sample.boardGrouping = "Section"
      var a = Todo(title: "First")
      var b = Todo(title: "Second")
      a.boardRank = 2
      b.boardRank = 1
      sample.items = [a, b]
      _ = sample.sections
      check(sample.boardCanUseListPlan(until: dayEnd), "All open tasks can reuse List")
      check(try sample.boardProjection().cards[""]?.map(\.id) == [b.id, a.id],
        "Board applies its own ranks to cached List rows")
      b.completed = Date()
      sample.items = [a, b]
      check(!sample.boardCanUseListPlan(until: dayEnd), "Closed tasks require the wider schedule")
      check(try sample.boardProjection().cards[""]?.map(\.id) == [b.id, a.id],
        "Board retains completed cards when List excludes them")
      sample.boardGrouping = "Tag"
      a.tagIDs = ["red", "blue", "red"]
      b.tagIDs = ["red"]
      sample.items = [a, b]
      let tagged = try sample.boardProjection()
      check(tagged.cards["red"]?.map(\.id) == [b.id, a.id] && tagged.cards["blue"]?.map(\.id) == [a.id],
        "Multi-tag cards appear once in each column in rank order")
      a.title = "Edited"
      sample.items = [b, a]
      let refreshed = try sample.boardProjection()
      check(tagged.cards["blue"]?.first?.task.title == "First" &&
        refreshed.cards["blue"]?.first?.task.title == "Edited",
        "A retained card reads the matching revision after the source changes order")
    }
    check(w.plan.alerts[extra.id.uuidString] == [alert.addingTimeInterval(-3600), alert.addingTimeInterval(-300), alert], "Persisted alerts")
    func filterButtonSize() -> CGSize {
      let bar = PaneNavigationBar(w: w, owner: w)
      bar.frame = CGRect(x: 0, y: 0, width: 700, height: WindowChrome.barHeight)
      bar.apply(w.paneChromeState(for: w.resolvedPageRoute))
      bar.layoutSubtreeIfNeeded()
      guard let button = bar.subviews.compactMap({ $0 as? BoardButton }).first(where: {
        $0.accessibilityLabel()?.hasPrefix("Filter") == true
      }) else { preconditionFailure("Filter button missing from pane navigation bar") }
      return button.frame.size
    }
    let inactiveSize = filterButtonSize()
    let ready = TaskRule(field: "status", value: "ready")
    let backlog = TaskRule(field: "status", value: "backlog")
    w.toggleFilterValue(ready)
    check(Set(w.visible.map(\.id)) == [root.id, extra.id], "Match a single status")
    w.toggleFilterValue(backlog)
    check(w.visible.count == 3 && w.filterConditions.count == 1, "Statuses are alternatives")
    w.toggleFilterValue(TaskRule(field: "priority", value: "3"))
    check(w.visible.map(\.id) == [root.id] && w.filterConditions.count == 2, "Intersect properties")
    check(filterButtonSize() == inactiveSize, "Filter button keeps its footprint")
    check(w.saveView(named: "Ready and high priority"), "Save a list view")
    let scoped = w.savedViews[0]
    w.browse(.today)
    check(w.savedViews.isEmpty, "List views stay out of Today")
    w.openSavedView(scoped)
    check(w.group == p.id && w.visible.map(\.id) == [root.id], "Palette restores list and predicates")
    check(w.deleteView(scoped), "Remove a saved list view")
    // Saving a copy preserves the default tab's working filters.
    check(w.activeView == .defaultView && w.visible.map(\.id) == [root.id], "Deletion restores the working default")
    w.clearFilterCriteria()
    check(w.group == p.id && w.visible.count == 3 && w.savedViews.isEmpty, "Deletion keeps the list and tasks")
    w.applySavedFilter(scoped.filter!)
    let layoutRevision = w.rowsRevision
    let listSnapshot = w.sections
    await w.prepareBoard()
    for mode in [TaskLayout.board, .matrix, .list, .matrix, .board] {
      w.layout = mode
      check(w.paneLayout == .list && w.layout == mode, "Share a pane while changing active layout")
      let projected = try w.boardProjection()
      check(projected.cards.values.flatMap { $0.map(\.id) } == [root.id], "Board preserves filter")
      let visible = Set(w.visible.map(\.id))
      check(w.matrixRows().map { $0.map(\.id) } == w.plan.matrix.map { $0.filter(visible.contains) },
        "Matrix preserves filtered ordering")
      check(w.rowsRevision == layoutRevision && listSnapshot.count == w.sections.count
        && zip(listSnapshot, w.sections).allSatisfy { $0.sharesTaskSnapshot(with: $1) },
        "Switching layouts keeps prepared rows")
    }
    w.layout = .timeline
    check(w.paneLayout == .timeline, "Timeline has its own pane")
    check(w.scheduleRows.map(\.id) == [root.id], "Preserve conditions across layouts")
    w.browse(.today)
    check(!w.hasActiveFilter, "Independent destination")
    w.browse(group: p.id)
    check(w.visible.map(\.id) == [root.id] && w.filterConditions.count == 2, "Restore list conditions")
    w.layout = .list
    w.toggleFilterValue(ready)
    check(w.visible.isEmpty && w.emptyTitle == "No matching tasks", "Filtered empty state")
    let emptyBoard = try w.boardProjection()
    check(emptyBoard.isEmpty && w.matrixRows().allSatisfy(\.isEmpty), "Filter invalidates both projections")
    w.replaceCondition("status")
    check(w.visible.map(\.id) == [root.id], "Remove a condition")
    w.toggleFilterValue(TaskRule(field: "tag", value: "one"))
    w.toggleFilterValue(TaskRule(field: "tag", value: "two"))
    check(w.filter.tag == nil && w.selectedValues("tag").count == 2, "Use one label predicate")
    w.toggleFilterValue(TaskRule(field: "tag", value: "two"))
    check(w.filter.tag == "one" && w.activeRuleConditions.count == 1, "Restore single label")
    w.setSort("priority")
    w.clearFilterCriteria()
    check(!w.hasActiveFilter && w.filter.sort == "priority" && w.visible.count == 3, "Reset preserves display")
    w.setSort(nil)
    w.applySavedFilter(SearchFilter(tag: "one", rule: TaskRule(field: "tag", value: "one")))
    check(w.filter.rule == nil && w.filterConditions.count == 1, "Normalize duplicate saved labels")
    w.clearFilterCriteria()
    func graph(_ focus: UUID, flow: String? = nil, projection: GraphProjection = .dependencies) throws -> GraphSnapshot {
      let request = try Storage.Request(.tasks, .graph(
        projection: projection.rawValue, focus: focus.uuidString, depth: nil, direction: nil,
        flow: flow, hideCompleted: nil, projectId: nil, ids: nil, relations: nil, domains: nil))
      return try Storage.perform(request, as: GraphSnapshot.self).rows!.first!
    }
    let dependencyGraph = try graph(waiting.id)
    check(
      dependencyGraph.nodes.count == 2
        && dependencyGraph.edges.first?.source == "Tasks/" + root.id.uuidString,
      "Typed dependency graph")
    if ProcessInfo.processInfo.environment["HARU_RENDER"] != nil {
      try await renderNative(
        HaruGraphView(w: w, projection: .dependencies, focus: waiting.id),
        width: 840, height: 500, name: "dependencies", dark: nil)
    }
    check(w.restructure(w.item(root.id)!, "checklist"), "Convert")
    let children = w.visible.filter { $0.parentID == root.id.uuidString }
    check(children.count == 2 && w.item(root.id)!.body.contains("[x]"), "Preserve checked items")
    check(w.plan.reverse?[root.id.uuidString] == [waiting.id], "Blocks")
    let query = try Storage.Request(.tasks, .graph(
      projection: "all", focus: children[0].id.uuidString, depth: 2, direction: "both",
      flow: "spatial", hideCompleted: false, projectId: nil, ids: nil,
      relations: ["parentOf", "blocks"], domains: nil))
    let connections = try Storage.perform(query, as: GraphSnapshot.self).rows!.first!
    check(connections.edges.contains {
      $0.kind == "parentOf" && $0.source == "Tasks/" + root.id.uuidString
        && $0.target == "Tasks/" + children[0].id.uuidString
    }, "Task connections include the actual parent")
    do {
      let local = TaskList()
      local.browse(.all)
      local.toggleSplit()
      let other = local.secondPane!
      check(local.scheduleGeneration != nil && other.scheduleGeneration == local.scheduleGeneration,
            "Both panes can project the loaded generation")
      let unsaved = Todo(title: "Local only")
      local.items.append(unsaved)
      other.browse(.all)
      check(local.scheduleGeneration == nil && other.scheduleGeneration == nil,
            "In-memory edits invalidate the stored projection in both panes")
      check(other.plan.order.contains(unsaved.id), "Schedule includes unsaved rows")
      let originalCount = other.listSummary(for: p.id).openCount
      local.items[local.items.count - 1].collectionID = p.id
      check(other.listSummary(for: p.id).openCount == originalCount + 1, "Split summaries track local edits")
      local.toggleSplit()
    }
    let navigation = TaskList()
    navigation.browse(group: p.id)
    navigation.layout = .board
    navigation.selected = children[0].id
    check(navigation.ownership(of: children[0]).map(\.id) ==
      ["list." + p.id, "task." + children[0].id.uuidString], "Task ownership")
    await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    navigation.showGraph(children[0].id)
    navigation.graphSelection = [root.id]
    check(navigation.graphFocus == children[0].id && navigation.layout == .board, "Stable graph origin")
    navigation.travel(back: true, in: navigation.visible)
    check(navigation.selected == children[0].id && navigation.graphFocus == nil, "Back to task")
    navigation.travel(back: false, in: navigation.visible)
    check(navigation.graphFocus == children[0].id, "Forward to connections")
    navigation.returnToGraphTask()
    check(navigation.selected == children[0].id && navigation.layout == .board, "Return preserves board")
    var timeline = root
    let created = Calendar.current.startOfDay(for: Date())
    timeline.created = created
    timeline.comments = [TaskComment(body: "Only in the document", at: created.addingTimeInterval(20))]
    timeline.activity = [700, 10, 30].map { seconds in
      TaskEvent(key: "priority", from: "", to: "1", at: created.addingTimeInterval(seconds))
    }
    let history = TaskActivityPopover.groupedEntries(for: timeline)
    check(history.count == 3, "Creation and two bounded bursts of activity")
    if case .changeGroup(_, let events) = history[1] {
      check(events.map { $0.0 } == [1, 2], "Activity is sorted chronologically")
    } else { preconditionFailure("Expected property changes after creation") }
    let breadcrumb = TaskBreadcrumbTitleControl(frame: .zero)
    var opened = false
    breadcrumb.onClick = { opened = true }
    breadcrumb.configure(title: "A", identifier: "TAS-8")
    let shortWidth = breadcrumb.intrinsicContentSize.width
    breadcrumb.configure(title: String(repeating: "Long title ", count: 20), identifier: "TAS-8")
    check(breadcrumb.intrinsicContentSize.width > shortWidth && breadcrumb.identifierText == "TAS-8",
          "Live breadcrumb measures the title and retains the identifier")
    check(breadcrumb.accessibilityPerformPress() && opened, "Accessible breadcrumb activation")
    let preference = navigation.rightSidebarVisible
    check(navigation.showsTaskDetail, "Board selection opens integrated details")
    let left = navigation.paneRestoration
    TaskCrumb.task(root).open(in: navigation)
    let right = navigation.paneRestoration
    TaskCrumb.list(p).open(in: navigation)
    check(!navigation.showsTaskDetail && navigation.rightSidebarVisible == preference,
          "List returns with its inspector preference")
    let legacySplit = TaskList.LegacySplit(left: left, right: right, rightActive: true)
    navigation.restoreLegacySplit(try JSONEncoder().encode(legacySplit))
    check(navigation.selected == root.id && navigation.secondPane == nil, "Restore only active destination")
    check(!navigation.accessoryVisible, "Integrated task hides the accessory")
    navigation.openViewSearch(initialQuery: root.name)
    navigation.highlighted = root.id
    check(navigation.handleViewSearchCommand(.submitInSplit) && navigation.secondPane?.selected == root.id,
      "Search opens the requested detail beside the current view")
    if let other = navigation.secondPane {
      check(other.ownsKeyboard && !navigation.ownsKeyboard, "Secondary pane receives keyboard focus")
      check(!other.openBeside(.collection(.today)) && !navigation.openBeside(.collection(.all)), "No nested splits")
      other.browse(.today)
      other.layout = .list
      check(navigation.group == p.id && navigation.selected == root.id, "Independent pane navigation")
      navigation.splitRatio = 0.42
      let split = try JSONDecoder().decode(TaskList.SplitState.self, from: JSONEncoder().encode(navigation.splitState!))
      navigation.closePane(other)
      check(navigation.ownsKeyboard && navigation.secondPane == nil, "Closing right restores focus")
      let restored = TaskList()
      restored.restoreSplit(split)
      check(restored.activePane.scope == .today && restored.splitRatio == 0.42, "Restore split ratio and focus")
      restored.closePane(restored)
      check(restored.scope == .today && restored.secondPane == nil, "Closing left promotes the right view")
    }
    do {
      let model = TaskList()
      model.browse(.today)
      model.layout = .list
      check(SidebarPage.allCases == [.properties, .tasks, .schedule], "Stable accessory order")
      check(model.accessory.page(in: model) == .schedule, "Today defaults to scheduling")
      model.browse(group: p.id)
      model.layout = .calendar
      let baseline = model.paneRestoration
      check(model.accessory.page(in: model) == .tasks, "Calendar defaults to Tasks")
      let session = model.accessory.session(in: model)
      session.anchor(model)
      check(session.unscheduled && session.source == "list." + p.id, "Calendar starts with unscheduled project work")
      let mainDate = model.workspaceCalendar.date
      session.calendar.date = mainDate.addingTimeInterval(86400)
      check(model.workspaceCalendar.date == mainDate, "Schedule date is independent")
      let projection = TaskList(projectionOf: model)
      projection.configureProjection(scope: .all, group: "", criteria: SearchFilter(), search: root.name)
      check(projection.matchingRows.contains { $0.id == root.id }, "Independent search projection")
      check(model.paneRestoration == baseline && model.secondaryLibrary == nil, "Accessory leaves view and split slot alone")
      model.accessory.select(.schedule, in: model)
      model.highlighted = root.id
      check(model.accessory.page(in: model) == .schedule, "Selection preserves explicit page")
      model.inspectProject(p.id)
      check(model.accessory.project == p.id && model.highlighted == root.id, "Explicit project preserves task highlight")
      model.rightSidebarVisible = preference
      model.layout = .matrix
      let matrix = model.accessory.session(in: model)
      check(matrix.criteria.rule?.children?.first?.field == "priority", "Matrix starts with unprioritized work")
      model.layout = .calendar
      check(model.accessory.session(in: model) === session, "Reentering Calendar restores its sidebar session")
      model.createTemporaryView()
      model.filter.starred = true
      let draft = model.activeView
      check(model.openBeside(.view(draft)), "Open temporary tab beside itself")
      model.secondPane?.filter.starred = false
      check(model.filter.starred && model.secondPane?.filter.starred == false, "Split draft filters are independent")
      let restored = TaskList()
      restored.restoreSplit(model.splitState!)
      check(restored.activeView == draft && restored.filter.starred && restored.secondPane?.filter.starred == false,
        "Restored temporary tabs retain independent filters")
      model.closePane(model.secondPane!)
      let invalid = TaskList.PaneRestoration(scope: Scope.all.rawValue, group: "", selected: UUID(),
        root: nil, view: nil, display: TaskViewPresentation(), filter: SearchFilter(), named: nil, portfolio: false)
      let fallback = TaskList()
      fallback.restoreSplit(.init(left: invalid, right: baseline, rightActive: false, ratio: 0.5))
      check(fallback.secondPane == nil && fallback.group == p.id, "A missing detail restores the surviving pane")
      model.browse(.trash)
      check(!model.accessoryVisible, "Trash starts with inspector closed")
      model.openCalendar()
      check(model.namedView == nil && model.layout == .calendar && model.canUseViews, "Calendar uses ordinary views")
    }
    let rows = navigation.visible
    if let first = rows.first, let last = rows.last {
      navigation.selected = first.id
      check(!navigation.taskNavigation.canGoPrevious, "First task has no predecessor")
      navigation.navigate(-1)
      check(navigation.selected == first.id, "Previous stays at boundary")
      if rows.count > 1 {
        navigation.navigate(1)
        check(navigation.selected == rows[1].id, "Next follows the displayed order")
        navigation.navigate(-1)
        check(navigation.selected == first.id, "Previous returns to the first task")
      }
      navigation.selected = last.id
      check(!navigation.taskNavigation.canGoNext, "Last task has no successor")
      navigation.navigate(1)
      check(navigation.selected == last.id, "Next stays at boundary")
    }
    let missing = UUID()
    navigation.selected = missing
    navigation.navigate(1)
    check(navigation.selected == missing && !navigation.taskNavigation.canGoPrevious &&
          !navigation.taskNavigation.canGoNext, "No unrelated navigation outside list")
    navigation.selected = nil
    navigation.layout = .list
    w.present(.related, [root])
    check(w.panel == nil && w.connection?.rows.first?.id == root.id, "Connection uses picker")
    w.connection = nil
    w.toggle(w.item(root.id)!)
    let prompt = w.feedback.confirmation
    check(prompt?.message == "2 subtasks are unfinished." && prompt?.kind == "tasks.confirmCompletion",
      "Ask before closing parent")
    check(w.feedback.displayedToasts.isEmpty, "Parent confirmation uses dialog, not toast")
    check(w.dismissCompletionToast() && w.item(root.id)?.completed == nil, "Dismiss without completing")
    if ProcessInfo.processInfo.environment["HARU_RENDER"] != nil {
      let preview = TaskList()
      preview.browse(group: p.id)
      preview.rightSidebarVisible = true
      preview.selected = root.id
      try await renderNative(Product(w: preview), width: 1120, height: 720, name: "task-document", dark: nil)
      var longTask = root
      longTask.comments = (1...20).map { TaskComment(body: "Comment " + String($0)) }
      let detail = TaskDetailView(w: preview, row: longTask)
      try await renderNative(detail, width: 1120, height: 380, name: "task-scrolled", dark: false) { view in
        @MainActor func descendants(_ node: NSView) -> [NSView] {
          [node] + node.subviews.flatMap { descendants($0) }
        }
        let views = descendants(view)
        guard let document = views.compactMap({ $0 as? NSScrollView }).first(where: {
          $0.bounds.width > 500 && ($0.documentView?.bounds.height ?? 0) > 600
        }), let priority = views.compactMap({ $0 as? NativeChoice.Button }).first(where: {
          $0.choice?.label == "Priority"
        }) else { preconditionFailure("Missing task document or property picker") }
        let origin = priority.convert(.zero as NSPoint, to: view)
        guard let scroller = document.verticalScroller else {
          preconditionFailure("Missing document scrollbar")
        }
        let track = scroller.convert(scroller.bounds, to: view)
        precondition(track.minX > origin.x && abs(track.maxX - view.bounds.maxX) <= 1,
                     "Document scrollbar belongs at the outer edge beyond properties")
        document.contentView.scroll(to: NSPoint(x: 0, y: 240))
        document.reflectScrolledClipView(document.contentView)
        view.layoutSubtreeIfNeeded()
        precondition(document.contentView.bounds.minY > 200, "Task document scrolls")
        precondition(priority.convert(.zero as NSPoint, to: view) == origin, "Properties stay fixed")
      }
      try await renderNative(Product(w: preview), width: 710, height: 530, name: "task-narrow", dark: false)
      preview.selected = children[0].id
      try await renderNative(Product(w: preview), width: 1260, height: 720, name: "task-child", dark: true)
      preview.showGraph(children[0].id)
      try await renderNative(Product(w: preview), width: 1260, height: 720, name: "task-connections", dark: false)
      preview.returnToGraphTask()
      preview.selected = nil
      try await renderNative(Product(w: preview), width: 1020, height: 680, name: "task-list", dark: nil)
      preview.layout = .board
      try await renderNative(Product(w: preview), width: 1240, height: 720, name: "board-card", dark: nil)
      for layout in [TaskLayout.matrix, .graph, .calendar, .timeline] {
        preview.layout = layout
        try await renderNative(Product(w: preview), width: 1100, height: 560,
          name: "task-inspector-" + layout.rawValue.lowercased(), dark: nil)
      }
      preview.rightSidebarVisible = false
      preview.layout = .calendar
      try await renderNative(Product(w: preview), width: 1280, height: 720, name: "task-calendar", dark: nil)
      preview.selected = root.id
      try await renderNative(Product(w: preview), width: 1440, height: 760, name: "task-wide", dark: true)
    }
    w.filter.rule = TaskRule(
      op: "all",
      children: [
        TaskRule(),
        TaskRule(
          op: "any",
          children: [
            TaskRule(field: "duration", op: "max", value: "15"),
            TaskRule(field: "effort", op: "min", value: "5"),
          ]),
      ])
    check(w.visible.map(\.id) == [extra.id], "Nested query")
    check(
      w.saveGroup(CollectionRecord(kind: .search, filter: w.filter, name: "Ten minutes")),
      "Save filter")
    w.filter = SearchFilter()
    let doneStage = Stage.standard.first { $0.id == "done" }!
    let readyStage = Stage.standard.first { $0.id == "ready" }!
    let startedStage = Stage.standard.first { $0.id == "started" }!
    let previousAutoComplete = UserDefaults.standard.object(forKey: Storage.autoCompleteParentKey)
    UserDefaults.standard.set(true, forKey: Storage.autoCompleteParentKey)
    check(w.change(children, "stage", .stage(doneStage)), "Finish both")
    UserDefaults.standard.set(previousAutoComplete, forKey: Storage.autoCompleteParentKey)
    check(
      w.item(root.id)?.completed != nil && w.item(waiting.id)?.status == "ready"
        && w.plan.progress[p.id] == [3, 5], "Cascade")
    w.reverseChange()
    check(
      w.item(root.id)?.completed == nil && w.item(waiting.id)?.status == "backlog", "Atomic undo")
    w.reverseChange(redo: true)
    check(w.plan.effort?[p.id] == [5, 7], "Weighted progress")
    check(w.change([w.item(waiting.id)!], "stage", .stage(plan.stages[3])), "Custom stage")
    check(w.item(waiting.id)?.focusStart != nil, "Focus")
    check(w.item(waiting.id)?.estimate == 40, "Apply stage rule")
    w.reverseChange()
    check(
      w.item(waiting.id)?.estimate == nil && w.item(waiting.id)?.focusStart == nil,
      "Undo stage and rule")
    w.reverseChange(redo: true)
    check(TaskList().item(waiting.id)?.estimate == 40, "Reopen with stage rule result")
    check(w.change([w.item(waiting.id)!], "stage", .stage(doneStage)), "Done")
    check(
      w.item(waiting.id)?.sessions?.count == 1 && w.plan.progress[p.id] == [4, 5],
      "Completed from board")
    check(w.change([w.item(waiting.id)!], "stage", .stage(readyStage)), "Reopen")
    let stale = w.item(waiting.id)!
    check(w.change([stale], "priority", .number(3)), "Edit priority")
    check(
      !w.change([extra, stale], "deadline", .date(Date())) && w.item(extra.id)?.date == nil,
      "Conflict rollback")
    w.error = nil
    check(w.restructure(w.item(root.id)!, "copyTree"), "Copy task tree")
    check(w.items.count == 8, "Clone children")
    let fresh = TaskList()
    fresh.browse(group: p.id)
    check(fresh.items.count == 8 && fresh.currentProject?.planning == plan, "Reopen")
    check(
      fresh.change([fresh.item(waiting.id)!], "stage", .stage(plan.stages[3])),
      "Move to proofreading")
    check(
      fresh.change([fresh.item(extra.id)!], "stage", .stage(startedStage)), "Move to started")
    let board = try Storage.schedule(
      fresh.items, scope: "Project", until: Date(), workflows: fresh.workflows, includeClosed: true)
    check(
      board.order.count == 8 && board.stages?[root.id.uuidString] == "done", "Closed board cards")
    let result = try TaskAccess.report(day: Date(), visible: fresh.visible.map(\.id))
    check(result.insights?[p.id]?.weeks.count == 8, "Project insights")
    if ProcessInfo.processInfo.environment["HARU_RENDER"] != nil {
      let today = Calendar.current.startOfDay(for: .now)
      func day(_ n: Int) -> Date { Calendar.current.date(byAdding: .day, value: n, to: today)! }
      func sample(_ title: String, _ from: Int, _ to: Int, _ list: String, due: Bool = false) -> ScheduleMark {
        let row = Todo(title: title, taskDate: TaskDate(day(from), end: due ? nil : day(to)))
        return ScheduleMark(id: row.id.uuidString, title: title, start: day(from), last: day(to),
          kind: due ? .deadline : .work, task: row, group: list, heading: list,
          tint: list == "Print" ? NSColor.systemIndigo : NSColor.systemTeal)
      }
      let marks = [sample("Choose stock", -13, -9, "Print"), sample("Review proofs", -3, 2, "Print"),
        sample("Send to printer", 3, 3, "Print", due: true), sample("Pick up prints", 7, 7, "Print"),
        sample("Book studio", -2, -2, "Studio"), sample("Plan lighting", 1, 5, "Studio")]
      for dark in [false, true] {
        for zoom in ScheduleZoom.allCases {
          let canvas = ScheduleGrid(w: fresh, marks: marks, unscheduled: 3, open: { _ in }, initialZoom: zoom)
          for width: CGFloat in [425, 920] {
            try await renderNative(canvas, width: width, height: 360, name: "schedule-\(zoom.rawValue)-\(Int(width))-\(dark)", dark: dark)
          }
        }
        try await renderNative(TaskSidebarTasks(w: fresh, session: fresh.accessory.session(in: fresh)), width: 300, height: 500, name: "schedule-arrange-\(dark)", dark: dark)
        try await renderNative(ScheduleGrid(w: fresh, marks: [], unscheduled: 3, open: { _ in }),
          width: 620, height: 340, name: "schedule-empty-\(dark)", dark: dark)
      }
      try await renderNative(ProjectPortfolio(w: fresh), width: 750, height: 400, name: "portfolio", dark: nil)
      let filterPreview = TaskList()
      filterPreview.filter.starred = true
      let filterController = TaskFiltersController(filterPreview) {}
      let filterView = filterController.view
      let height = filterView.bounds.height
      check(height <= 410, "All quick filter actions fit without scrolling")
      try await renderNative(filterView, width: 310, height: height, name: "task-filter", dark: nil)
      let timelineReview = TaskReview(w: fresh, mode: .timeline, embeddedOpen: { _ in })
      let timelineView = timelineReview.view
      try await renderNative(timelineView,
        width: 920, height: 540, name: "task-timeline", dark: nil)
      try await renderBoard(fresh, width: 1050, height: 580, name: "board")
      let listProperties = fresh.listProperties
      fresh.listProperties = [.priority, .date, .estimate, .project, .subtasks]
      try await renderDisplay(fresh, layout: .list, name: "list-display")
      let previewSection = TaskSection(day: nil, rows: Array(fresh.visible.prefix(6)))
      for width: CGFloat in [420, 960] {
        let list = TaskListTable(w: fresh)
        list.frame.size = CGSize(width: width, height: 430)
        list.update(BoardStyle(dark: true), sections: [previewSection])
        try await renderNative(list, width: width, height: 430, name: "list-properties-\(Int(width))", dark: true)
      }
      fresh.listProperties = listProperties
      let originalProperties = fresh.boardProperties
      fresh.boardProperties = [.priority, .project, .subtasks]
      try await renderDisplay(fresh, layout: .board, name: "board-display")
      try await renderBoard(fresh, width: 1050, height: 480, name: "board-properties", dark: true)
      fresh.boardProperties = originalProperties
      let previousHidden = fresh.hiddenBoardColumnIDs
      fresh.hiddenBoardColumnIDs = ["backlog", "review", "done", "started"]
      try await renderBoard(fresh, width: 940, height: 580, name: "board-hidden", dark: true)
      fresh.hiddenBoardColumnIDs = previousHidden
      let overviewController = ProjectOverview(w: fresh, project: fresh.currentProject!, plan: plan)
      try await renderNative(
        overviewController.view, width: 520, height: 580, name: "project", dark: nil)
      let filtersController = SearchFilters(library: fresh, record: fresh.catalog.groups(.search)[0])
      try await renderNative(
        filtersController.view, width: 520, height: 630, name: "filters", dark: nil)
    }
    let first = fresh.item(extra.id)!
    let second = fresh.item(waiting.id)!
    _ = try fresh.boardProjection()
    check(fresh.change([first, second], "boardRank"), "Reorder board")
    let rankedCards = try fresh.boardProjection().cards.values.flatMap { $0 }
    check(rankedCards.first { $0.id == first.id }?.boardRank == 0, "Board projection reflects rank")
    check(
      fresh.item(first.id)?.boardRank == 0 && fresh.item(second.id)?.boardRank == 1
        && fresh.item(first.id)?.position == first.position, "Board order independent of project")
    fresh.reverseChange()
    check(fresh.item(first.id)?.boardRank == nil, "Undo board order")
    let invalidStage = Stage(id: "done", name: "Invalid", category: "started")
    check(
      !fresh.change([fresh.item(first.id)!], "stage", .stage(invalidStage)),
      "Reject conflicting category")
    fresh.error = nil
    let parent = CollectionRecord(kind: .tag, exclusiveChildren: true, name: "Size")
    check(fresh.saveGroup(parent), "Save exclusive group")
    let small = CollectionRecord(kind: .tag, name: "Small", parentID: parent.id)
    let large = CollectionRecord(kind: .tag, name: "Large", parentID: parent.id)
    check(fresh.saveGroup(small) && fresh.saveGroup(large), "Save labels")
    for label in [small, large] {
      check(fresh.organize([fresh.item(extra.id)!], "tag", name: label.id), "Switch label")
    }
    check(fresh.item(extra.id)?.tagIDs == [large.id], "One label per group")
    var merge = fresh.catalog.records.first { $0.id == large.id }!
    merge.mergedInto = small.id
    check(fresh.saveGroup(merge) && fresh.item(extra.id)?.tagIDs == [small.id], "Merge tags")
    fresh.projectAction(fresh.currentProject!, copy: true)
    check(
      fresh.currentProject?.planning?.milestones.first?.id != plan.milestones[0].id,
      "Distinct milestone identities")
    check(fresh.plan.progress[fresh.group] == [0, 8], "Project template starts open")
    let project = fresh.currentProject!
    check(project.created != nil && project.created != p.created, "Copy gets its own creation date")
    check(
      fresh.template(project.id, revision: project.revision, saving: true), "Save project template")
    let snapshot = fresh.templates.first!
    check(snapshot.created != nil, "Task template has a creation date")
    check(
      fresh.template(snapshot.id, revision: snapshot.revision, saving: false), "Instantiate project"
    )
    check(
      fresh.plan.progress[fresh.group] == [0, 8] && fresh.group != project.id,
      "Independent project template")
    let copyTasks = fresh.items.filter { $0.collectionID == fresh.group }
    let remapped = copyTasks.first { $0.title == waiting.title }?.dependencies?.first
    check(
      remapped != root.id.uuidString
        && copyTasks.contains(where: {
          $0.id.uuidString == remapped
            && $0.milestoneID == fresh.currentProject?.planning?.milestones.first?.id
        }), "Internal blockers and milestones follow the copy")
    let source = fresh.item(root.id)!
    check(
      fresh.template(source.id.uuidString, revision: source.revision, saving: true),
      "Save task tree")
    let tree = fresh.templates.first { $0.projectTemplate == false }!
    let count = fresh.items.count
    check(
      fresh.template(tree.id, revision: tree.revision, saving: false)
        && fresh.items.count == count + 3, "Instantiate task tree")
    let a = Todo(title: "Confirm copy", estimate: 10, completed: Date(), revision: 1)
    let b = Todo(title: "Approve artwork", estimate: 20, revision: 1)
    let c = Todo(
      title: "Prepare files", body: "See [artwork](" + b.referenceText + ")",
      estimate: 15, dependencies: [a.id.uuidString, b.id.uuidString], revision: 1)
    let d = Todo(
      title: "Send to printer", body: "Print [files](" + c.referenceText + ")",
      estimate: 5, dependencies: [a.id.uuidString, c.id.uuidString], revision: 1)
    _ = try TaskAccess.create([a, b, c, d])
    fresh.reload()
    let chain = try graph(d.id, flow: "vertical")
    check(
      chain.criticalMinutes == 40 && chain.edges.filter(\.blocking).count == 2,
      "Blocker path stops at completed work")
    let spatial = try graph(d.id, flow: "spatial")
    check(spatial.order == chain.order && spatial.edges.allSatisfy { $0.points.isEmpty },
          "Native graph receives semantic edges without redundant layout")
    check(!fresh.connectTasks([c], to: b, tool: .require), "Reject duplicate graph dependency")
    fresh.error = nil
    check(!fresh.connectTasks([b], to: d, tool: .require), "Reject transitive graph cycle")
    fresh.error = nil
    check(fresh.connectTasks([d], to: b, tool: .require), "Connect from graph")
    check(fresh.item(d.id)?.dependencies?.contains(b.id.uuidString) == true, "Graph dependency stored")
    fresh.reverseChange()
    check(fresh.item(d.id)?.dependencies?.contains(b.id.uuidString) == false, "Undo graph connection")
    let desktop = try graph(d.id, flow: "horizontal")
    check(desktop.order == chain.order && desktop.criticalPath == chain.criticalPath,
          "Changing flow preserves the execution plan")
    for (g, vertical) in [(chain, true), (desktop, false)] {
      let cards = Dictionary(uniqueKeysWithValues: g.nodes.map { ($0.key, $0) })
      check(g.edges.count == 4 && g.edges.contains { $0.points.count > 3 },
            "The bridge preserves long dependency routes")
      for edge in g.edges {
        let source = cards[edge.source]!
        let target = cards[edge.target]!
        check(vertical ? source.y + g.cardHeight < target.y : source.x + g.cardWidth < target.x,
              "Prerequisites precede dependent cards")
        check(edge.points.count >= 2 && edge.points.allSatisfy {
          $0.count == 2 && (0...g.width).contains($0[0]) && (0...g.height).contains($0[1])
        }, "Every waypoint fits the native viewport")
      }
    }
    let network = try graph(c.id, flow: "horizontal", projection: .backlinks)
    check(network.nodes.count == 3 && network.edges.count == 2, "Bidirectional task backlinks")
    if ProcessInfo.processInfo.environment["HARU_RENDER"] != nil {
      try await renderNative(
        HaruGraphView(w: fresh, projection: .dependencies, focus: d.id),
        width: 1020, height: 520, name: "graph", dark: nil)
      try await renderNative(
        HaruGraphView(w: fresh, projection: .backlinks, focus: c.id),
        width: 980, height: 500, name: "backlinks", dark: nil)
    }
    try await automationTests(fresh)
    unifiedListSystemTests(fresh)
    let timer = Todo(title: "Pomodoro", taskDate: TaskDate(.now), priority: 3, revision: 1)
    _ = try TaskAccess.create([timer])
    let app = TaskList()
    check(app.plan.matrix.first?.contains(timer.id) == true, "Important and urgent task")
    app.browse(.all)
    let matrix = PriorityMatrix(w: app, open: { _ in })
    check(!matrix.move([timer], to: 0), "Ignore same-quadrant drops")
    check(matrix.move(app.droppedTasks(from: [timer.referenceText]), to: 3), "Move to Reconsider")
    let dropDeadline = ContinuousClock.now + .seconds(5)
    while !app.plan.matrix[3].contains(timer.id), app.error == nil, ContinuousClock.now < dropDeadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    check(app.plan.matrix[3].contains(timer.id), "Drop clears urgency and importance")
    app.reverseChange()
    check(app.plan.matrix[0].contains(timer.id), "Undo matrix drop")
    check(app.change([app.item(timer.id)!], "focus", .number(25)), "Begin Pomodoro")
    let active = TaskList().item(timer.id)!
    let phases = try FocusPhase.plan(active)
    check(phases.count == 8 && phases[0].work && !phases[1].work, "Restore work and break intervals")
    if ProcessInfo.processInfo.environment["HARU_RENDER"] != nil {
      let focusReview = TaskReview(w: app, mode: .focus)
      let focusView = focusReview.view
      try await renderNative(focusView, width: 700, height: 590, name: "focus", dark: nil)
      matrix.frame.size = CGSize(width: 700, height: 590)
      matrix.update(BoardStyle())
      try await renderNative(matrix, width: 700, height: 590, name: "matrix", dark: nil)
    }
    check(app.change([active], "stop"), "Stop Pomodoro")
    check(TaskList().item(timer.id)?.pomodoro == nil, "Timer cleared")
    let raw = try JSONEncoder().encode(["action":"tickTick","zone":"UTC","body":"Title,List Name,Status,Priority\nReview,Work,0,5"])
    let preview = try JSONDecoder().decode(TickTickImport.Preview.self, from: Data(haruCommand(input: String(decoding: raw, as: UTF8.self)).utf8))
    check(preview.rows.first?.priority == 3, "Decode TickTick preview")
    let migration = try Storage.Request(.tasks, .importTickTick(body: "Title,List Name,Status,Priority\nReview,Work,0,5", parseZone: "UTC"), now: Date())
    _ = try Storage.perform(migration, as: String.self)
    let migrated = TaskList()
    check(migrated.items.contains { $0.title == "Review" && $0.priority == 3 && $0.collectionID != nil },
          "Reload imported TickTick project")
    app.receive(URL(string: "haru-tasks://clip?title=Read&source=https%3A%2F%2Fexample.org&text=First")!)
    let queue = CaptureQueue(kind: .tasks, name: "editing")
    let clip = try queue.read(queue.list().first!)
    check(clip.body == "Read\nFirst" && clip.url == "https://example.org", "Browser review draft")
    composerTests(fresh)
    contextualSidebarTests(fresh)
    subtaskHierarchyTests(fresh)
    do {
      let parent = Todo(title: "Submit report", revision: 1)
      let child = Todo(title: "Gather receipts", parentID: parent.id.uuidString, revision: 1)
      try TaskAccess.create([parent, child])
      fresh.reload()
      fresh.toggle(fresh.item(parent.id)!)
      guard let parentOnly = fresh.feedback.confirmation, let secondary = parentOnly.secondaryAction
      else { fatalError("Missing parent-only action") }
      check(parentOnly.title.contains(parent.title), "Identify the parent task")
      fresh.feedback.confirmation = nil
      secondary.handler()
      check(fresh.item(parent.id)?.completed != nil && fresh.item(child.id)?.completed == nil, "Parent only")
      fresh.reverseChange()
      fresh.toggle(fresh.item(parent.id)!)
      guard let all = fresh.feedback.confirmation else { fatalError("Missing complete-all action") }
      let extra = Todo(title: "Attach receipts", parentID: parent.id.uuidString, revision: 1)
      try TaskAccess.create([extra])
      fresh.reload()
      fresh.feedback.confirmation = nil
      all.primaryAction.handler()
      check(fresh.item(parent.id)?.completed == nil, "Reconfirm when subtasks change")
      guard let updated = fresh.feedback.confirmation else { fatalError("Missing refreshed completion choice") }
      fresh.feedback.confirmation = nil
      updated.primaryAction.handler()
      check([parent, child, extra].allSatisfy { fresh.item($0.id)?.completed != nil }, "Complete all")
      check(fresh.feedback.transient?.title == "3 tasks completed", "Complete-all emits one summary toast")
      fresh.reverseChange()
      check([parent, child, extra].allSatisfy { fresh.item($0.id)?.completed == nil }, "Undo complete all")
      check(fresh.feedback.transient == nil, "Undo invalidates stale summary toast")
    }
    do {
      let key = Storage.autoCompleteParentKey
      let previous = UserDefaults.standard.object(forKey: key)
      defer { UserDefaults.standard.set(previous, forKey: key) }
      let parent = Todo(title: "Prepare slides", revision: 1)
      let child = Todo(title: "Add charts", parentID: parent.id.uuidString, revision: 1)
      try TaskAccess.create([parent, child])
      fresh.reload()
      UserDefaults.standard.set(false, forKey: key)
      fresh.toggle(fresh.item(child.id)!)
      check(fresh.item(parent.id)?.completed == nil, "Leave parent open")
      fresh.reverseChange()
      UserDefaults.standard.set(true, forKey: key)
      fresh.toggle(fresh.item(child.id)!)
      check(fresh.item(parent.id)?.completed != nil, "Global preference completes existing parent")
      fresh.reverseChange()
      check(fresh.item(parent.id)?.completed == nil, "Undo automatic parent completion")
    }
    do {
      // Regression: pasting an image saves the attachment synchronously (posting a
      // Darwin change notification) and immediately schedules an async document write
      // for the inline embed. refreshFromSync() must defer until pending document
      // writes drain instead of overwriting the optimistic revision and bricking edits.
      let pasteTask = Todo(title: "things", body: "", revision: 1, collectionID: p.id)
      _ = try TaskAccess.create([pasteTask])
      w.reload()
      let pngBytes = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
        0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41,
        0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00,
        0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D,
        0xB0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E,
        0x44, 0xAE, 0x42, 0x60, 0x82,
      ])
      var synced = 0
      let firstRecord = try w.addAttachment(pngBytes, named: "Image.png", to: pasteTask.id, embedAt: nil)
      w.updateBodyAndEmbeds(
        "\u{fffc}\n", embeds: [DocumentEmbed(offset: 0, id: firstRecord.id)],
        for: pasteTask.id, runs: [])
      w.refreshFromSync { synced += 1 }
      w.updateBodyAndEmbeds(
        "\u{fffc}\nsdlfjlsd\nalsj", embeds: [DocumentEmbed(offset: 0, id: firstRecord.id)],
        for: pasteTask.id, runs: [])
      // Also verify pasting a second image while a background text write is still in flight
      // preserves the newly staged media bytes.
      let secondBytes = Data(pngBytes + [0x00])
      let secondRecord = try w.addAttachment(secondBytes, named: "Second.png", to: pasteTask.id, embedAt: nil)
      w.updateBodyAndEmbeds(
        "\u{fffc}\nsdlfjlsd\nalsj\n\u{fffc}\n",
        embeds: [
          DocumentEmbed(offset: 0, id: firstRecord.id),
          DocumentEmbed(offset: 16, id: secondRecord.id),
        ],
        for: pasteTask.id, runs: [])
      w.refreshFromSync { synced += 1 }
      let pasteDeadline = Date().addingTimeInterval(5)
      while w.hasPendingDocumentWrites || synced < 2 {
        try await Task.sleep(for: .milliseconds(5))
        precondition(Date() < pasteDeadline, w.error ?? "Paste + refreshFromSync timed out")
      }
      check(w.error == nil && !w.hasDrafts, "Paste + refreshFromSync must not leave unsaved drafts")
      w.reload()
      let persisted = w.item(pasteTask.id)!
      check(persisted.body == "\u{fffc}\nsdlfjlsd\nalsj\n\u{fffc}\n", "Persisted body after image paste")
      check(persisted.embeds?.count == 2, "Persisted embeds after image paste")
      check((try? w.file(firstRecord.key, for: pasteTask.id)) == pngBytes, "First pasted image persisted")
      check((try? w.file(secondRecord.key, for: pasteTask.id)) == secondBytes, "Second pasted image persisted")
      print("PASS image paste + refreshFromSync deferred document write isolation")
    }
    try await completionAcceptanceTests()
    registryCommandTests()
    try scheduleTests()
    print("PASS priority matrix, focus restore, TickTick preview and browser draft")
    print("PASS task workflows, selection rollback, undo, filters, templates and reload")
  }
  @MainActor static func habitTests() async throws {
    let w = TaskList()
    func check(_ ok: Bool, _ message: String) { precondition(ok, message + " " + (w.error ?? "")) }
    let calendar = Calendar.current
    let today = calendar.startOfDay(for: Date())
    let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
    w.browse(.habits)
    w.openComposer()
    check(w.composer.draft.habitGoal == HabitGoal(), "Default daily habit")
    w.composer.draft.title = "Read"
    check(w.composer.submit(in: w), "Create from composer")
    w.browse(.today)
    w.showCompletedInList = false
    check(w.listHabitRows.count == 1 && w.items.isEmpty, "Appears only as a habit")
    let read = w.listHabitRows[0]
    await Task.yield()
    w.openHabit(read.record)
    check(w.contextualSelection == .habit(read.record.id), "Habit inspector selection")
    w.travel(back: true, in: w.visible)
    check(w.scope == .today && w.selectedHabit == nil, "Back to Today")
    w.travel(back: false, in: w.visible)
    check(w.selectedHabit?.id == read.record.id, "Forward to habit")
    w.travel(back: true, in: w.visible)
    var widget = HabitWidgetState()
    func project() { w.reconcileHabits(&widget, now: today) { $0 == read.record.id } }
    project()
    check(widget.rows.count == 7 && widget.rows.allSatisfy { $0.habit == read.record.id }, "Opted-in dates only")
    let cell = widget.rows[0]
    try widget.tap(id: cell.id, expected: 0, subtract: false, now: today)
    check(widget.amount(cell) == 1, "Immediate widget feedback")
    check((try? widget.tap(id: cell.id, expected: 0, subtract: false, now: today)) == nil, "Reject duplicate")
    check((try? widget.tap(id: cell.id, expected: 1, subtract: false, now: tomorrow)) == nil, "Reject stale day")
    let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HARU_TEST_DIR"]!)
    let store = HabitWidgetStore(root: folder, key: SymmetricKey(size: .bits256))
    try store.update { $0 = widget }
    let saved = try store.read()
    check(saved == widget, "Widget survives extension exit")
    project()
    check(widget.pending.isEmpty && widget.rows.first?.amount == 1, "Host accepts widget check-in")
    try widget.tap(id: cell.id, expected: 1, subtract: false, now: today)
    project()
    check(widget.rows.first?.amount == 0, "Undo from widget")
    let suite = "test." + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let events = HabitActivitySource(defaults: prefs)
    events.record(.journal)
    check(events.days(.journal).isEmpty, "No Journal events without opt-in")
    prefs.set(Kind.journal.rawValue, forKey: "HabitSource." + read.record.id)
    w.applyHabitActivity(events, preferences: prefs)
    events.record(.journal)
    events.record(.journal)
    w.applyHabitActivity(events, preferences: prefs)
    check(events.days(.journal).count == 1 && w.listHabitRows.isEmpty, "Journal check-in")
    check(w.setMeasuredAmount(read.record.id, amount: 0), "Reset measured value")
    w.applyHabitActivity(events, preferences: prefs)
    check(!w.listHabitRows.isEmpty, "Do not undo a manual correction")
    check(!w.setMeasuredAmount(read.record.id, amount: 2), "Binary amount limit")
    check(w.checkIn(read, amount: 1), "Check in")
    check(w.listHabitRows.isEmpty, "Hide completed habit")
    w.showCompletedInList = true
    check(w.listHabitRows.first?.complete == true, "Completed habit")
    w.showHabits = false
    check(w.listHabitRows.isEmpty, "Display preference")
    w.showHabits = true
    let start = calendar.dateInterval(of: .weekOfYear, for: today)!.start
    var weekly = HabitGoal(from: HabitGoal.dayKey(start), schedule: .weekly, target: 150, unit: .minutes)
    let record = CollectionRecord(habit: HabitDefinition(goals: [weekly]), kind: .habit, name: "Exercise")
    check(w.saveGroup(record), "Weekly habit")
    var history = Catalog()
    for offset in 0..<2000 {
      let owner = offset < 30 ? record.id : "other"
      let day = HabitGoal.dayKey(calendar.date(byAdding: .day, value: -offset, to: today)!)
      let log = HabitCheckIn(habitID: owner, day: day, amount: offset)
      history.records.append(CollectionRecord(checkIn: log, id: owner + ":" + day, kind: .habitDay, name: ""))
    }
    let logs = HabitIndex(history, activityFor: record.id).activity
    check(logs.map(\.amount) == Array(1..<30), "Activity newest first, skipping empty and unrelated days")
    let activityRows = HabitActivityRowsView()
    func page(_ count: Int) {
      activityRows.update(entries: logs.prefix(count), habit: record.habit, locale: .current)
      check(activityRows.arrangedSubviews.count == count, "Activity page size")
    }
    page(12)
    let top = activityRows.arrangedSubviews.first
    page(24)
    check(activityRows.arrangedSubviews.first === top, "Retain previous page")
    page(1)
    page(0)
    let first = HabitIndex(w.catalog).progress(record, on: start)!
    check(w.checkIn(first, amount: 90), "Backdate")
    let second = calendar.date(byAdding: .day, value: 1, to: start)!
    check(HabitIndex(w.catalog).progress(record, on: second)?.total == 90, "Carry within week")
    let next = calendar.date(byAdding: .day, value: 7, to: start)!
    check(HabitIndex(w.catalog).progress(record, on: next)?.total == 0, "Reset weekly")
    check(!w.checkIn(HabitIndex(w.catalog).progress(record, on: tomorrow)!, amount: 1), "Reject future")
    w.error = nil
    weekly.schedule = .weekdays
    weekly.weekdays = [calendar.component(.weekday, from: today)]
    check(w.saveGroup(CollectionRecord(habit: HabitDefinition(goals: [weekly]), kind: .habit, name: "Practice")), "Fixed schedule")
    w.browse(.upcoming)
    check(w.habitRows(on: tomorrow, agenda: true).map { $0.record.name } == ["Read"], "Only fixed dates")
    w.browse(.habits)
    try await renderNative(HabitTracker(w: w, count: 7),
      width: 780, height: 320, name: "habits", dark: nil)
    check(w.planHabit(record.id, on: tomorrow.addingTimeInterval(10 * 3600), timed: true), "Plan weekly goal")
    let scheduled = w.catalog.activeGroup(record.id)!
    check(HabitIndex(w.catalog).progress(scheduled, on: tomorrow, scheduledOnly: true)?.plannedMinute == 600, "One explicit time")
    let token = UUID()
    for _ in 0..<2 {
      check(w.creditHabitFocus(record.id, day: HabitGoal.dayKey(start), session: token, minutes: 12), "Credit Focus")
    }
    check(HabitIndex(w.catalog).progress(scheduled, on: start)?.amount == 102, "Focus retry is idempotent")
    w.reconcileHabits(&widget, now: today) { $0 == record.id }
    let exercise = widget.rows[0]
    try widget.tap(id: exercise.id, expected: exercise.amount, subtract: false, now: today)
    check(widget.total(exercise) == 107, "Five minutes from widget")
    check(w.setMeasuredAmount(record.id, amount: exercise.amount + 7), "Measured minutes")
    w.reconcileHabits(&widget, now: today) { $0 == record.id }
    check(widget.pending.isEmpty && widget.rows[0].total == 109, "Newer amount wins")
    w.error = nil
    check(w.setMeasuredAmount(record.id, amount: exercise.amount), "Restore measured minutes")
    w.openHabit(scheduled)
    check(w.prospectiveHabit?.id == record.id, "Focus target follows detail")
    let habitDetail = HabitDetail(w: w, record: scheduled)
    let habitInspector = HabitInspector(w: w, record: scheduled)
    let habitInspectorView = habitInspector.view
    let habitHost = NSView(frame: CGRect(x: 0, y: 0, width: 980, height: 650))
    habitDetail.frame = CGRect(x: 0, y: 0, width: 700, height: 650)
    habitInspectorView.frame = CGRect(x: 700, y: 0, width: 280, height: 650)
    habitHost.addSubview(habitDetail)
    habitHost.addSubview(habitInspectorView)
    try await renderNative(habitHost, width: 980, height: 650, name: "habit-detail", dark: nil)
    w.browse(.habits)
    check(w.trashCollection(read.record), "Trash habit")
    check(w.trashedContainers.count == 1, "Shared Trash")
    check(w.restoreCollection(w.trashedContainers[0]), "Restore")
    let reopened = TaskList()
    check(HabitIndex(reopened.catalog).progress(read.record, on: today)?.complete == true, "Restored history")
    check(w.trashCollection(w.catalog.groups(.habit).first { $0.id == read.record.id }!), "Trash again")
    check(w.emptyTrash() && HabitIndex(w.catalog).entries[read.id] == nil, "Purge check-ins")
    let practice = w.catalog.groups(.habit).first { $0.name == "Practice" }!
    w.stopTracking(practice)
    check(w.items.count == 1, "Create recurring task")
    let source = w.items[0]
    w.trackHabit(source)
    check(w.items.isEmpty && w.selectedHabit?.habit?.sourceTask == source.id, "Convert without duplication")
    w.stopTracking(w.selectedHabit!)
    check(w.items.count == 1 && w.items[0].id == source.id, "Restore original identity")
    print("Habit workflows passed")
  }

  @MainActor static func checkTooltipContent() {
    var option = HaruSelectionOption(id: 1, title: "Proofs", subtitle: "Print")
    precondition(option.tooltip == HaruTooltipContent(title: "Proofs", description: "Print"))
    option.isEnabled = false
    option.disabledReason = "Archived"
    precondition(option.tooltip == HaruTooltipContent(title: "Proofs", description: "Archived"))

    let action = PaletteItem(id: "new", title: "New task", subtitle: "Inbox", shortcut: "⌘N", action: .execute {})
    precondition(action.tooltip == HaruTooltipContent(title: "New task", description: "Inbox", shortcut: .newTask))
  }

  @MainActor static func completionAcceptanceTests() async throws {
    let probe = "Atomic completion \(UUID().uuidString.prefix(8))"
    _ = try TaskAccess.create([Todo(title: probe, revision: 1)])
    let fresh = TaskList()
    fresh.browse(.all)
    fresh.reload()
    guard let task = fresh.items.first(where: { $0.title == probe }) else {
      fatalError("Missing completion probe task")
    }
    let host = CompletionUndoHost(text: "Review 3pm")
    let undo = UndoManager()
    undo.groupsByEvent = false
    defer { undo.removeAllActions() }
    let window = NSWindow(
      contentRect: NSRect(x: -3000, y: 100, width: 420, height: 180),
      styleMask: .borderless, backing: .buffered, defer: false)
    let anchor = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 180))
    window.contentView = anchor
    let controller = TaskCompletionController()
    controller.configure(library: fresh, excludingTaskID: task.id, enableDuplicates: false) { action in
      Todo.prepareCompletionAction(action, to: task.id, in: fresh)
    }
    let editor = TaskTitleEditorAdapter(
      snapshot: {
        TaskTitleEditorSnapshot(text: host.text, selection: host.selection, isComposing: false)
      },
      replace: { range, replacement in host.replace(range, replacement, undo: undo) },
      undoManager: { undo })

    func present() async {
      controller.titleFieldDidChange(
        text: host.text, selection: host.selection, isComposing: false,
        anchorRect: NSRect(x: 20, y: 20, width: 1, height: 16),
        in: anchor, editor: editor)
      let deadline = Date().addingTimeInterval(2)
      while !controller.isActive && Date() < deadline {
        try? await Task.sleep(for: .milliseconds(5))
      }
      precondition(controller.isActive, "Completion session did not present")
    }

    // A stale live snapshot must reject acceptance without mutating either side.
    await present()
    host.text = "Review 3pm changed"
    host.selection = NSRange(location: host.text.utf16.count, length: 0)
    precondition(controller.titleFieldHandleKey(.tab))
    precondition(fresh.item(task.id)?.taskDate == nil && host.text == "Review 3pm changed",
      "Stale editor snapshot leaked a property mutation")
    precondition(controller.titleFieldHandleKey(.escape) == false)

    // Accepting the date candidate removes the token and schedules the task.
    host.text = "Review 3pm"
    host.selection = NSRange(location: host.text.utf16.count, length: 0)
    await present()
    precondition(controller.titleFieldHandleKey(.tab))
    guard let scheduled = fresh.item(task.id)?.taskDate else {
      fatalError("Completion did not schedule the task")
    }
    precondition(scheduled.kind == .instant, "Partial acceptance did not use the time span parse")
    precondition(host.text == "Review", "Slash token was not removed with its leading space")

    // One undo group restores both the task property and the editor text.
    undo.undo()
    precondition(fresh.item(task.id)?.taskDate == nil, "Undo kept the completion property")
    precondition(host.text == "Review 3pm", "Undo did not restore the editor text")
    undo.redo()
    precondition(fresh.item(task.id)?.taskDate == scheduled, "Redo lost the completion property")
    precondition(host.text == "Review", "Redo did not restore the accepted text")
    window.orderOut(nil)

    // Natural-language date mentions in rich-text editors use the shared suggestion surface.
    let picker = EditorSuggestions()
    var body = "Meet tomorro"
    var caret = NSRange(location: body.utf16.count, length: 0)
    var mentionedSource = ""
    var mentionedRange = NSRange(location: NSNotFound, length: 0)
    var shown = 0
    picker.selection = { (body, caret) }
    picker.textAtCaret = { (body as NSString, caret) }
    picker.position = { shown += 1 }
    picker.dateMentionRequest = { source, range in
      mentionedSource = source
      mentionedRange = range
    }
    picker.willEdit(NSRange(location: caret.location, length: 0), replacement: "w")
    body += "w"
    caret = NSRange(location: body.utf16.count, length: 0)
    picker.changed()
    let mentionDeadline = Date().addingTimeInterval(2)
    while shown == 0 && Date() < mentionDeadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    precondition(shown == 1, "Natural-language date mention did not present")
    precondition(picker.handle(.accept), "Date mention did not accept")
    let calendar = Calendar.current
    let expectedDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: .now))!
    let parts = calendar.dateComponents([.year, .month, .day], from: expectedDay)
    let expectedSource = String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    precondition(mentionedSource == expectedSource, "Date mention source \(mentionedSource) != \(expectedSource)")
    precondition(mentionedRange == NSRange(location: 5, length: 8),
      "Date mention range \(mentionedRange) did not cover the phrase")
    picker.dismiss()
  }

  @MainActor static func registryCommandTests() {
    let journal = Set(EditorCommandRegistry.candidates(for: .journal).map(\.id))
    precondition(["prompt", "gratitude", "reflection", "mood"].allSatisfy(journal.contains))
    precondition(!journal.contains("reference") && !journal.contains("labels"))
    let notes = Set(EditorCommandRegistry.candidates(for: .notes).map(\.id))
    precondition(notes.contains("reference") && notes.contains("table") && notes.contains("fence"))
    precondition(!notes.contains("labels") && !notes.contains("prompt"))
    let tasks = Set(EditorCommandRegistry.candidates(for: .tasks).map(\.id))
    precondition(tasks.contains("reference") && tasks.contains("labels") && tasks.contains("subtask"))
    precondition(tasks.contains("table") && !tasks.contains("prompt"))

    let w = TaskList()
    for descriptor in EditorCommandRegistry.candidates(for: .tasks) {
      let picker = EditorSuggestions()
      picker.configure(w, id: UUID())
      let body = "/" + descriptor.id
      let caret = NSRange(location: body.utf16.count, length: 0)
      var fired = ""
      picker.textAtCaret = { (body as NSString, caret) }
      picker.selection = { (body, caret) }
      picker.position = {}
      picker.apply = { _ in fired = "apply" }
      picker.removeRange = { _ in }
      picker.insertRich = { _, _, _ in fired = "rich" }
      picker.insertCommand = { command, _ in fired = "command:" + command }
      picker.attachFileRequest = { _ in fired = "attach" }
      picker.recordAudioRequest = { _ in fired = "audio" }
      picker.linkRequest = { _ in fired = "link" }
      picker.embedRequest = { kind, _ in fired = "embed:" + kind.rawValue }
      picker.extraCommands = ["draw", "labels", "subtask"].map { id in
        (id: id, title: id, perform: { fired = "extra:" + id })
      }
      picker.willEdit(NSRange(location: 0, length: 0), replacement: "/")
      picker.willEdit(NSRange(location: 1, length: 0), replacement: descriptor.id)
      picker.changed()
      precondition(picker.handle(.accept), "Command /\(descriptor.id) did not open")
      let expected: String
      switch descriptor.id {
      case "task", "reference": expected = "embed:Tasks"
      case "note": expected = "embed:Notes"
      case "journal": expected = "embed:Journal"
      case "file", "media": expected = "attach"
      case "audio": expected = "audio"
      case "link": expected = "link"
      case "draw", "labels", "subtask": expected = "extra:" + descriptor.id
      case "collapse", "footnote", "date", "mermaid", "latex": expected = "command:" + descriptor.id
      default: expected = "rich"
      }
      precondition(fired == expected,
        "Command /\(descriptor.id) routed to \(fired), expected \(expected)")
      picker.dismiss()
    }
    print("PASS authoritative slash registry execution for \(EditorCommandRegistry.descriptors.count) descriptors")
  }

  @MainActor static func scheduleTests() throws {
    let calendar = Calendar.current
    let day = calendar.startOfDay(for: .now)
    func date(_ n: Int) -> Date { calendar.date(byAdding: .day, value: n, to: day)! }
    let point = Todo(title: "Midnight", taskDate: TaskDate(day, timed: true))
    let allDay = Todo(title: "All day", taskDate: TaskDate(day), estimate: 45)
    precondition(point.taskDate!.overdue(at: day.addingTimeInterval(1)))
    precondition(!allDay.taskDate!.overdue(at: day.addingTimeInterval(1)))
    precondition(point.hourlyDrop(at: day).kind == .instant)
    let interval = allDay.hourlyDrop(at: day)
    precondition(interval.reservedMinutes == 45)
    precondition(interval.onDay(day).kind == .dayRange)
    let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: day)!
    var draft = TaskDateDraft(nil)
    precondition(draft.value?.kind == .day)
    draft.range = true
    draft.pick(tomorrow)
    precondition(draft.value == nil)
    draft.pick(day)
    precondition(draft.value == TaskDate(day, end: tomorrow))
    draft.timed = true
    precondition(draft.value?.kind == .timeRange)
    draft.range = false
    precondition(draft.value?.kind == .instant)
    let range = Todo(title: "Both days", taskDate: TaskDate(day, end: tomorrow))
    let index = CalendarDayIndex(tasks: [range], events: [], days: [day, tomorrow], year: false)
    precondition(index.tasks[day]?.first?.id == range.id && index.tasks[tomorrow]?.first?.id == range.id)
    let legacy = LegacySchedule(date: tomorrow, planned: day, duration: 120)
    precondition(legacy.needsReview && legacy.resolved?.kind == .day)
    let encoded = try JSONEncoder().encode(point)
    let decoded = try JSONDecoder().decode(Todo.self, from: encoded)
    precondition(decoded.taskDate == point.taskDate)
    let plan = InputPlan.read("Review tomorrow 9-10am", .tasks, "capture", [])
    precondition(plan?.fields.taskDate?.reservedMinutes == 60)
    let compound = InputPlan.read("Review tomorrow 3pm", .tasks, "capture", [])
    let spans = compound?.spans ?? []
    precondition(spans.first(where: { $0.text == "tomorrow" })?.fields?.taskDate?.kind == .day,
      "Date span inherited the aggregate time parse")
    precondition(spans.first(where: { $0.text == "3pm" })?.fields?.taskDate?.kind == .instant,
      "Time span did not get an independent parse")
    let a = Todo(title: "Plan", taskDate: TaskDate(day, end: day.addingTimeInterval(1800), timed: true), estimate: 30, revision: 1)
    let tooltip = ScheduleMark(id: a.id.uuidString, title: a.title, start: day, last: day,
      kind: .work, task: a).tooltip
    precondition(tooltip.title == a.title)
    precondition(tooltip.details.first?.value == a.taskDate?.label)
    let b = Todo(title: "Ship", taskDate: TaskDate(date(3)), revision: 1)
    _ = try TaskAccess.create([a, b])
    let w = TaskList()
    w.browse(.all)
    w.layout = .timeline
    let old = [w.item(a.id)!, w.item(b.id)!]
    let drops = TaskDate.hourlyDrops(old, at: day)
    precondition(drops[1].start == drops[0].due)
    let slot = TaskDate.firstSlot(in: DateInterval(start: day, end: tomorrow),
      busy: [DateInterval(start: day, end: drops[1].due)], minutes: 45)
    precondition(slot?.start == drops[1].due && slot?.reservedMinutes == 45)
    precondition(w.change(old, "schedule", .taskDates([a.id.uuidString: drops[0], b.id.uuidString: drops[1]])))
    precondition(w.item(b.id)?.taskDate == drops[1])
    w.reverseChange()
    precondition(w.item(b.id)?.taskDate == b.taskDate)
    w.editSchedule([w.item(a.id)!, w.item(b.id)!], edge: .move, days: 2)
    let reader = TaskList()
    precondition(reader.item(a.id)?.scheduledStart == date(2) && reader.item(b.id)?.scheduledStart == date(5))
    precondition(reader.item(a.id)?.date == date(2).addingTimeInterval(1800) && reader.item(a.id)?.estimate == 30)
    w.reverseChange()
    precondition(w.item(a.id)?.scheduledStart == day && w.item(b.id)?.scheduledStart == date(3))
    let stale = w.item(a.id)!
    w.editSchedule([stale], edge: .trailing, days: 2)
    precondition(w.item(a.id)?.estimate == 30 && w.item(a.id)?.taskDate?.reservedMinutes == calendar.dateComponents([.minute], from: day, to: date(2)).minute! + 30)
    w.editSchedule([stale, w.item(b.id)!], edge: .move, days: 1)
    precondition(w.error != nil && w.item(b.id)?.scheduledStart == date(3))
    w.error = nil
    w.browse(.inbox)
    precondition(!w.supportsTimeline && w.layout != .timeline)
    print("PASS timeline batch move, reload, undo, resize and stale cancellation")
  }
  @MainActor static func composerTests(_ w: TaskList) {
    w.reload()
    // 1. Context inheritance: Today -> Inbox + scheduled today
    w.browse(.today)
    precondition(!w.createInlineTask("   ") && !w.composer.isPresented)
    precondition(w.createInlineTask("  Proof tomorrow at 5pm  "))
    w.reload()
    precondition(w.visible.contains {
      $0.title == "Proof tomorrow at 5pm" && $0.collectionID == nil && $0.body.isEmpty
    }, "Quick add preserves literal titles and inherits Today")
    precondition(!w.composer.isPresented)
    w.openComposer()
    precondition(w.composer.isPresented, "Composer opens")
    precondition(w.composer.effectiveProjectID == nil, "Today inherits Inbox")
    precondition(w.composer.effectiveTaskDate?.start != nil, "Today inherits scheduled today")
    // Empty/inherited-only draft discards immediately on dismiss
    w.composer.dismiss()
    precondition(!w.composer.isPresented, "Composer dismisses")

    // 2. Context inheritance: Project + non-default board group status
    let haru = w.catalog.groups(.project).first!
    w.browse(group: haru.id)
    let planned = Calendar.current.startOfDay(for: Date())
    let quick = TaskCreationContext(
      origin: .boardGroup, projectId: haru.id, statusId: "started",
      taskDate: TaskDate(planned))
    precondition(!w.createInlineTask("  ", context: quick))
    precondition(w.createInlineTask("  Board quick add  ", context: quick))
    precondition(!w.composer.isPresented && w.items.contains {
      $0.title == "Board quick add" && $0.collectionID == haru.id
        && $0.status == "started" && $0.scheduledStart == planned
    })
    var expanded = quick
    expanded.initialTitle = "Board draft"
    w.openComposer(expanded)
    precondition(w.composer.draft.title == "Board draft" && w.composer.effectiveTaskDate?.start == planned)
    precondition(w.composer.effectiveProjectID == haru.id, "Inherits project")
    precondition(w.composer.effectiveStatusID == "started", "Inherits non-default status")

    // 3. Explicit clearing beats inherited values
    w.composer.setStatus(nil, defaultStageID: "ready")
    precondition(w.composer.effectiveStatusID == nil, "Explicitly cleared status")

    // 4. Meaningful draft retention and restoration across navigation
    w.composer.draft.title = "Retained offline draft"
    w.composer.dismiss()
    precondition(!w.composer.isPresented, "Dismissed with meaningful draft")
    w.browse(.inbox)
    w.openComposer()
    precondition(w.composer.draft.title == "Retained offline draft", "Restores retained draft")
    precondition(w.composer.effectiveProjectID == haru.id, "Retains original project context")

    // 5. Continuous creation retains original creation context, clears per-task overrides
    w.composer.setPriority(3)
    let beforeCount = w.items.count
    precondition(w.composer.submit(in: w, continueAdding: true), "Submit and continue")
    precondition(w.items.count == beforeCount + 1, "Task created")
    precondition(w.composer.isPresented, "Stays open for continuous creation")
    precondition(w.composer.draft.title.isEmpty, "Title cleared after continuous submit")
    precondition(w.composer.effectivePriority == nil, "Per-task override cleared")
    precondition(w.composer.effectiveProjectID == haru.id, "Original project context retained")
    precondition(w.composer.effectiveStatusID == "started", "Original status context retained")

    // 6. Idempotent creation prevents duplicate tasks for same operationID
    let opID = UUID().uuidString
    let dupTask = Todo(title: "Idempotent check", revision: 1)
    _ = try! TaskAccess.create([dupTask], requestID: opID)
    _ = try! TaskAccess.create([dupTask], requestID: opID)
    w.reload()
    precondition(w.items.filter { $0.title == "Idempotent check" }.count == 1, "Idempotent dedup")

    // 7. Discard warnings when content exists (dismiss, explicit discard, replace retained draft)
    w.composer.requestDismiss()
    precondition(!w.composer.isPresented && w.composer.pendingDiscardPrompt == nil, "Empty/inherited draft closes without warning")

    w.openComposer()
    w.composer.draft.title = "Unsaved task"
    w.composer.requestDismiss()
    precondition(w.composer.isPresented, "Dismiss with content keeps composer open pending confirmation")
    precondition(w.composer.pendingDiscardPrompt == .dismissWithChanges, "Shows dismiss warning when content exists")
    precondition(!w.composer.submit(in: w), "Return cannot submit behind a draft warning")
    w.composer.cancelDiscardPrompt()
    precondition(w.composer.isPresented && w.composer.pendingDiscardPrompt == nil, "Keep Editing cancels warning")

    w.composer.requestDiscard()
    precondition(w.composer.pendingDiscardPrompt == .explicitDiscard, "Explicit discard asks for confirmation")
    w.composer.cancelDiscardPrompt()
    precondition(w.composer.pendingDiscardPrompt == nil && w.composer.isPresented, "Cancel explicit discard keeps draft")

    w.composer.requestDismiss()
    w.composer.confirmSaveDraftAndDismiss()
    precondition(!w.composer.isPresented && w.composer.pendingDiscardPrompt == nil, "Save Draft closes and retains")

    let boardCtx = TaskCreationContext(origin: .boardGroup, projectId: haru.id, statusId: "started")
    w.openComposer(boardCtx)
    precondition(!w.composer.isPresented, "Opening contextual composer with retained draft waits for confirmation")
    precondition(
      w.composer.pendingDiscardPrompt == .replaceRetainedDraft(context: boardCtx, draftTitle: "Unsaved task"),
      "Shows replace warning with existing draft title"
    )
    w.composer.resumeRetainedDraft(in: w)
    precondition(w.composer.isPresented && w.composer.draft.title == "Unsaved task", "Resume restores retained draft")

    w.composer.confirmSaveDraftAndDismiss()
    w.openComposer(boardCtx)
    w.composer.confirmReplaceRetainedDraft(with: boardCtx, in: w)
    precondition(w.composer.isPresented && w.composer.draft.title.isEmpty, "Replace clears retained draft and opens new")
    precondition(w.composer.effectiveProjectID == haru.id && w.composer.effectiveStatusID == "started", "Applies new context")

    w.composer.draft.title = "To be discarded"
    w.composer.requestDiscard()
    w.composer.confirmDiscardDraft()
    precondition(!w.composer.isPresented && w.composer.draft.title.isEmpty, "Confirm discard clears draft and closes")

    // 8. Inline subtask creation when task detail is open vs floating fallback when closed
    let parentTask = Todo(title: "Parent task", revision: 1, collectionID: haru.id)
    _ = try! TaskAccess.create([parentTask])
    w.reload()
    w.selected = parentTask.id
    w.openSubtaskComposer(for: parentTask)
    precondition(
      w.inlineSubtaskComposer.isActive(for: parentTask.id, surface: .detail),
      "Subtask opens inline when parent detail is selected"
    )
    precondition(!w.composer.isPresented, "Inline subtask does not open floating modal")
    precondition(
      w.inlineSubtaskComposer.effectiveParentID == parentTask.id.uuidString
        && w.inlineSubtaskComposer.effectiveProjectID == haru.id,
      "Inline subtask inherits parent and project"
    )
    w.inlineSubtaskComposer.draft.title = "Inline child"
    let beforeChild = w.items.count
    w.inlineSubtaskComposer.revealDescription()
    precondition(w.inlineSubtaskComposer.isPresented && w.items.count == beforeChild,
      "Moving to the subtask description leaves the draft open")
    w.inlineSubtaskComposer.draft.description = "First line\nSecond line"
    w.inlineSubtaskComposer.setPriority(2)
    precondition(w.inlineSubtaskComposer.submit(in: w), "Inline subtask submits")
    precondition(w.items.count == beforeChild + 1, "Exactly one subtask created")
    precondition(!w.inlineSubtaskComposer.isPresented, "Inline subtask closes after submit")
    precondition(
      w.items.contains {
        $0.title == "Inline child" && $0.parentID == parentTask.id.uuidString
          && $0.body == "First line\nSecond line"
          && $0.collectionID == haru.id && $0.priority == 2
      },
      "Inline subtask persisted with parent, project, and priority"
    )
    w.selected = nil
    w.openSubtaskComposer(for: parentTask)
    precondition(w.composer.isPresented && !w.inlineSubtaskComposer.isPresented, "Falls back to modal when detail not open")
    w.composer.discardDraft()
    print("PASS context-aware task composer workflows")
  }
  static func checkTaskAllocation() {
    for count in [0, 1, 2, 3, 4, 100, 1000] {
      for length in [24, 55, 112] {
        let names = Array(repeating: CGFloat(length), count: min(3, count))
        let overflow = (0...3).map { CGFloat(20 + String(count - $0).count * 7) }
        let labels = TaskRowLayout.Labels(count: count, names: names, overflow: overflow)
        for budget in 0...240 {
          let fit = labels.fit(CGFloat(budget))
          precondition(fit.width <= CGFloat(budget) && fit.visible <= min(count, 3))
          if fit.width > 0 {
            let hidden = count - fit.visible
            let gaps = max(0, fit.visible - (hidden > 0 ? 0 : 1))
            let expected = CGFloat(fit.visible * length + gaps * 4) + (hidden > 0 ? overflow[fit.visible] : 0)
            precondition(fit.width == expected)
          }
        }
      }
    }
    for width in stride(from: 0, through: 1800, by: 7) {
      for mask in 0..<64 {
        let items: [TaskRowLayout.Candidate] = (0..<6).compactMap { i in
          guard mask & (1 << i) != 0 else { return nil }
          return .init(preferred: CGFloat(90 + i * 3), minimum: CGFloat(16 + i), importance: 20 * i,
            continuous: i % 2 == 0, intermediate: i == 5 ? 60 : nil)
        }
        for editing in [true, false] {
          let span = CGFloat(width)
          let sizes = TaskRowLayout.allocate(items, span: span, title: 5000, editing: editing)
          let used = sizes.filter { $0 > 0 }.reduce(CGFloat.zero) { $0 + $1 + 8 }
          precondition(used <= span - min(span, max(120, span * 0.4)) + 0.001)
          precondition(sizes == TaskRowLayout.allocate(items, span: span, title: 5000, editing: !editing))
        }
      }
    }

  }

  @MainActor static func subtaskHierarchyTests(_ w: TaskList) {
    checkTaskAllocation()
    let sequentialID = UUID().uuidString
    let firstStep = Todo(title: "First", position: 0, collectionID: sequentialID)
    let nextStep = Todo(title: "Next", dependencies: [firstStep.id.uuidString], waiting: true,
      position: 1, collectionID: sequentialID)
    let projection = try! Storage.schedule([firstStep, nextStep], scope: "All", until: Date(), sequential: [sequentialID])
    let reasons = projection.availabilityReasons?[nextStep.id.uuidString]
    precondition(projection.blocked == [nextStep.id] && reasons?.manual == true)
    precondition(reasons?.blockers == [firstStep.id.uuidString] && reasons?.predecessor == firstStep.id.uuidString)
    precondition(Set<TaskPropertyKey>.defaultList.contains(.created))
    precondition(TaskPropertyKey.migrated(["status", "date"]) == [.date])
    let legacyStatus = try! JSONDecoder().decode(TaskViewPresentation.self,
      from: Data(#"""
      {"layout":"List","includeSublists":true,"showCompleted":false,
       "statusLabelMode":"always","listProperties":["status","date"]}
      """#.utf8))
    precondition(legacyStatus.comparable == TaskViewPresentation(listProperties: ["date"]).comparable)
    precondition(Set(TaskPropertyKey.listKeys).count == TaskPropertyKey.listKeys.count)
    // 1. Row geometry invariants
    precondition(TaskRowMetrics.indentation == 20, "Indentation per depth must be 20pt")
    precondition(TaskRowMetrics.selectionLane == 24, "Selection lane must be 24pt")
    precondition(TaskRowMetrics.priorityLane == 24, "Priority lane must be 24pt")
    precondition(TaskRowMetrics.completionLane == 22, "Lifecycle lane must be 22pt")
    precondition(TaskRowMetrics.rowHeight == 34, "Row height remains 34pt")
    precondition(
      TaskRowMetrics.outlineX(depth: 1) - TaskRowMetrics.outlineX(depth: 0) == TaskRowMetrics.indentation,
      "Outline shifts strictly by indentation"
    )
    let compactLeading = TaskLeadingLayout(showsPriority: false)
    let priorityLeading = TaskLeadingLayout(showsPriority: true)
    precondition(
      compactLeading.completionCenterX(depth: 2)
        == TaskRowMetrics.outlineX(depth: 2) + TaskRowMetrics.completionLane / 2,
      "Completion center shifts with depth without a reserved disclosure lane"
    )
    precondition(
      priorityLeading.priorityWidth == 24
        && priorityLeading.contentX(depth: 0)
          == TaskRowMetrics.outlineX(depth: 0) + TaskRowMetrics.priorityLane
            + TaskRowMetrics.completionLane + TaskRowMetrics.titleSpacing,
      "Priority lane precedes lifecycle and title without changing depth indentation"
    )
    precondition(
      compactLeading.contentX(depth: 0)
        == TaskRowMetrics.outlineX(depth: 0) + TaskRowMetrics.completionLane + TaskRowMetrics.titleSpacing,
      "Disabled priority removes the entire lane"
    )

    // 2. Shared priority, lifecycle, disclosure and Date presentation
    precondition(TaskPriorityGlyph(priority: nil) == .none && TaskPriorityGlyph(priority: 3) == .high,
      "Existing numeric priority maps onto shared glyph states")
    let priorityBox = CGRect(x: 0, y: 0, width: 12, height: 12)
    let menuBox = priorityBox.insetBy(dx: -2, dy: -2)
    for glyph in TaskPriorityGlyph.allCases {
      let ink = glyph.path(in: priorityBox)
      let bounds = ink.boundingBoxOfPath
      precondition(priorityBox.contains(bounds) && abs(bounds.midX - 6) < 0.01 && abs(bounds.midY - 6) < 0.01)
      precondition(ink == glyph.path(in: menuBox), "Menu padding must not enlarge the priority glyph")
      func marked(_ x: CGFloat, _ y: CGFloat) -> Bool { ink.contains(CGPoint(x: x, y: y)) }
      switch glyph {
      case .high: precondition(marked(6, 2) && marked(6, 6.5) && !marked(6, 4))
      case .medium: precondition(marked(6, 4) && !marked(6, 8) && !marked(6, 6))
      case .low: precondition(marked(6, 8) && !marked(6, 4) && !marked(6, 6))
      case .none: precondition(marked(3, 6) && !marked(6, 6) && marked(9, 6))
      }
    }
    let readyStage = Stage.standard.first { $0.id == "ready" }!
    let customReady = Stage(id: "proof", name: "Proofreading", category: "ready")
    precondition(
      TaskLifecycleGlyph.resolve(completed: false, canceled: false,
        stage: readyStage, defaultActiveStage: readyStage) == .checkbox,
      "The workflow's ordinary active state uses a neutral checkbox"
    )
    precondition(
      TaskLifecycleGlyph.resolve(completed: false, canceled: false,
        stage: customReady, defaultActiveStage: readyStage) == .workflow(customReady),
      "A distinct custom status keeps its expressive workflow glyph"
    )
    precondition(
      TaskLifecycleGlyph.resolve(completed: true, canceled: false,
        stage: customReady, defaultActiveStage: readyStage) == .completed,
      "Terminal state wins over workflow status"
    )
    // Unified completion and workflow presentation contract
    let regularPresentation = TaskStatePresentation.resolve(
      taskName: "Buy groceries", completed: false, canceled: false,
      workflowStages: nil, resolvedStage: nil
    )
    precondition(regularPresentation.interaction == .toggleCompletion
      && !regularPresentation.isWorkflow
      && !regularPresentation.showsCompletionPreviewOnHover, "Regular tasks toggle completion without a workflow picker")
    let workflowTodoPresentation = TaskStatePresentation.resolve(
      taskName: "Calendar integration", completed: false, canceled: false,
      workflowStages: Stage.standard, resolvedStage: readyStage
    )
    precondition(workflowTodoPresentation.interaction == .selectWorkflowStatus
      && workflowTodoPresentation.isWorkflow
      && !workflowTodoPresentation.showsCompletionPreviewOnHover
      && workflowTodoPresentation.glyph == .checkbox,
      "Todo uses the leading checkbox to open the status picker")
    let workflowActiveStage = Stage.standard.first { $0.id == "started" }!
    let workflowActivePresentation = TaskStatePresentation.resolve(
      taskName: "Calendar integration", completed: false, canceled: false,
      workflowStages: Stage.standard, resolvedStage: workflowActiveStage
    )
    precondition(workflowActivePresentation.interaction == .selectWorkflowStatus
      && workflowActivePresentation.glyph == .workflow(workflowActiveStage),
      "In progress uses the leading workflow icon")
    let workflowDoneStage = Stage.standard.first { $0.id == "done" }!
    let workflowDonePresentation = TaskStatePresentation.resolve(
      taskName: "Shipped feature", completed: true, canceled: false,
      workflowStages: Stage.standard, resolvedStage: workflowDoneStage
    )
    precondition(workflowDonePresentation.interaction == .selectWorkflowStatus
      && workflowDonePresentation.isCompleted
      && !workflowDonePresentation.showsCompletionPreviewOnHover,
      "Completed workflow tasks still open the status picker on click"
    )
    precondition(workflowDonePresentation.glyph == .completed)
    let review = TaskStatePresentation.resolve(taskName: "Review", completed: false, canceled: false,
      workflowStages: Stage.standard, resolvedStage: Stage.standard.first { $0.id == "review" })
    precondition(review.accessibilityLabel.contains("In review") && review.tooltip.contains("In review"))
    let request = LabelCreationRequest(name: "  Picker test  ", colorID: TagColor.purple.id)
    let createdLabel = w.createTag(request)!
    precondition(createdLabel.color == "purple" && createdLabel.name == "Picker test")
    let existingLabel = w.createTag(LabelCreationRequest(name: "picker TEST", colorID: "blue"))
    precondition(existingLabel?.id == createdLabel.id && existingLabel?.color == "purple")
    precondition(w.catalog.label(named: "Picker test")?.id == createdLabel.id)
    precondition(w.createTag(LabelCreationRequest(name: "   ", colorID: "red")) == nil)
    precondition(TaskDisclosureMetrics.width(for: "2/5") >= 28
      && TaskDisclosureMetrics.width(for: "127/185") > TaskDisclosureMetrics.width(for: "2/5"),
      "Disclosure width accommodates large fractions")

    precondition(Set<TaskPropertyKey>.defaultList.contains(.date))
    precondition(TaskPropertyKey.migrated(["planned"]).contains(.date),
      "Saved planned visibility migrates to Date")

    // 2b. Deterministic task row geometry & overflow invariants
    do {
      let cell = AppKitTaskCell(frame: CGRect(x: 0, y: 0, width: 640, height: 34))
      let artwork = AppKitTaskCell.Artwork()
      let style = TaskCellStyle(BoardStyle(displayScale: 2, dark: false, rtl: false))
      let allProps: Set<TaskPropertyKey> = [.priority, .identifier, .date, .project, .labels, .created, .subtasks, .blocked]
      let sampleSection = TaskSection(day: nil, label: "Tasks", rows: [])

      let geomProject = CollectionRecord(kind: .project, color: "blue", icon: "folder", name: "Design System Overhaul")
      let geomTag = CollectionRecord(kind: .tag, color: "orange", name: "High Impact UI")
      _ = w.saveGroup(geomProject)
      _ = w.saveGroup(geomTag)

      // Build a real nested hierarchy (depth 0 -> 1 -> 2 -> 3 -> 4) with subtasks
      var chain = [Todo]()
      var parentID: String? = nil
      for level in 0...4 {
        let t = Todo(
          title: level == 4
            ? "Audit and consolidate horizontal row layout across active, history, and trash surfaces"
            : "Nested level \(level) parent container task",
          taskDate: TaskDate(Date().addingTimeInterval(3600), end: Date().addingTimeInterval(86400), timed: true),
          priority: 3,
          parentID: parentID,
          focusStart: level == 4 ? Date().addingTimeInterval(-420) : nil,
          reminder: Date().addingTimeInterval(1800),
          created: Date().addingTimeInterval(-86400 * 5),
          revision: 1,
          collectionID: geomProject.id,
          tagIDs: [geomTag.id]
        )
        chain.append(t)
        parentID = t.id.uuidString
      }
      // Give the deepest node a child so subtask disclosure is also populated
      let leafChild = Todo(title: "Leaf subtask", parentID: chain.last!.id.uuidString, revision: 1, collectionID: geomProject.id)
      _ = try! TaskAccess.create(chain + [leafChild])
      w.browse(.all)
      w.reload()
      for t in chain { w.expandSubtree(of: t.id) }

      let widths: [CGFloat] = [320, 480, 640, 800, 1200]

      func assertNonOverlapping(_ snap: TaskRowLayoutSnapshot, context: String) {
        if let tf = snap.titleFrame {
          precondition(tf.maxX <= snap.trailingMinX + 0.5,
            "Title overflowed trailing region (\(tf.maxX) > \(snap.trailingMinX)) in \(context)")
        }
        let sorted = snap.parts.sorted { $0.frame.minX < $1.frame.minX }
        for i in 0..<max(0, sorted.count - 1) {
          let a = sorted[i]
          let b = sorted[i + 1]
          precondition(a.frame.maxX <= b.frame.minX + 0.5,
            "Overlapping parts \(a.kind)(\(a.frame)) and \(b.kind)(\(b.frame)) in \(context)")
        }
      }

      for width in widths {
        for level in chain.indices {
          let row = chain[level]
          cell.frame = CGRect(x: 0, y: 0, width: width, height: 34)
          cell.configure(w, row: row, section: sampleSection, properties: allProps,
            width: width, artwork: artwork, style: style)
          let snap = cell.layoutSnapshot()
          assertNonOverlapping(snap, context: "active w=\(width) d=\(level)")
          if width <= 480 {
            precondition(snap.overflowPropertyIDs.contains(.created),
              "Suppressed creation timestamps must remain accessible at w=\(width) d=\(level)")
          }
          precondition(cell.baseHeight == 34 && !snap.parts.contains { $0.kind == "more" })
          let disclosure = snap.parts.first { $0.kind == "subtaskDisclosure" }!
          precondition(disclosure.frame.minX == snap.titleFrame!.maxX + 6)
          let created = snap.parts.first { $0.kind == "property.\(TaskLinePriority.created.rawValue)" }
          precondition(width < 520 ? created == nil : created?.frame.maxX == width - 24)
          precondition(created?.editable != true)
          let beforeTitle = snap.titleFrame
          let beforeTrailing = snap.trailingMinX
          cell.movePointer(to: CGPoint(x: width / 2, y: 17))
          let hoveredSnap = cell.layoutSnapshot()
          precondition(hoveredSnap.titleFrame == beforeTitle && hoveredSnap.trailingMinX == beforeTrailing,
            "Row hover must not shift geometry at w=\(width) d=\(level)")
          cell.clearHover()
        }
      }

      for (i, count) in [0, 1, 2, 3, 4, 100, 1000].enumerated() {
        var sample = chain[0]
        sample.title = ["", "A", "中文", "🧑🏾‍💻", "مرحبا", "語", "Task"][i] + String(repeating: "界", count: i * 80)
        sample.tagIDs = Array(repeating: geomTag.id, count: count)
        cell.configure(w, row: sample, section: sampleSection, properties: allProps,
          width: 1400, artwork: artwork, style: style)
        let snap = cell.layoutSnapshot()
        assertNonOverlapping(snap, context: "labels=\(count)")
        let labels = snap.parts.filter { $0.kind.hasPrefix("label.") }
        precondition(labels.count <= 4 && labels.isEmpty == (count == 0))
        if let first = labels.first, let last = labels.last {
          precondition(last.frame.maxX - first.frame.minX <= 240)
          let named = labels.filter { $0.text == geomTag.name }.count
          precondition(named <= 3 && labels.allSatisfy(\.editable))
          if count > named { precondition(last.text == "+\(count - named)" && labels.count == named + 1) }
        }
      }

      let originalProperties = w.listProperties
      let styles = [style, TaskCellStyle(BoardStyle(displayScale: 2, dark: true, rtl: true))]
      var sample = chain[0]
      sample.created = nil
      sample.section = "Section"
      sample.waiting = true
      sample.someday = true
      precondition(w.availability(for: sample) == .waiting)
      sample.canceled = .now
      precondition(w.availability(for: sample) == nil)
      for appearance in styles {
        for width in widths {
          cell.configure(w, row: sample, section: sampleSection, properties: Set(TaskPropertyKey.listKeys),
            width: width, artwork: artwork, style: appearance)
          let snapshot = cell.layoutSnapshot()
          precondition(!snapshot.parts.contains { $0.kind == "property.\(TaskLinePriority.created.rawValue)" })
          let frames = snapshot.parts.map(\.frame).sorted { $0.minX < $1.minX }
          precondition(frames.allSatisfy { $0.minX >= 0 && $0.maxX <= width })
          precondition(zip(frames, frames.dropFirst()).allSatisfy { $0.maxX <= $1.minX })
        }
      }
      precondition(w.listProperties == originalProperties)

      // History presentation: normal contrast (no strikethrough), protected right-aligned timestamp,
      // and zero overlap even on very short titles at narrow widths.
      let completedTask = Todo(
        title: "Milk",
        taskDate: TaskDate(Date().addingTimeInterval(-3600), timed: true),
        completed: Date().addingTimeInterval(-600),
        revision: 1,
        collectionID: geomProject.id,
        tagIDs: [geomTag.id]
      )
      w.browse(.all)
      cell.frame = CGRect(x: 0, y: 0, width: 480, height: 34)
      cell.configure(w, row: completedTask, section: sampleSection, properties: allProps,
        width: 480, artwork: artwork, style: style)
      precondition(cell.layoutSnapshot().titleHasStrikethrough == true,
        "Completed task outside History retains strikethrough")

      w.browse(.done)
      for width in widths {
        cell.frame = CGRect(x: 0, y: 0, width: width, height: 34)
        cell.configure(w, row: completedTask, section: sampleSection, properties: allProps,
          width: width, artwork: artwork, style: style)
        let snap = cell.layoutSnapshot()
        precondition(snap.isHistory && snap.mode == .completed && snap.titleHasStrikethrough == false,
          "History rows render completed titles without strikethrough")
        precondition(snap.parts.contains(where: { $0.kind == "time" }),
          "History rows display completion timestamp in protected lane at w=\(width)")
        assertNonOverlapping(snap, context: "history w=\(width)")
      }
      w.browse(.inbox)
      print("PASS deterministic task row geometry, History styling, hover stability and overflow invariants")
    }

    // 3. Real hierarchy: selection, collapse preservation, hidden count, and keyboard navigation
    w.browse(.inbox)
    w.endSelection()
    let root = Todo(title: "Hierarchy Root", revision: 1)
    let childA = Todo(title: "Hierarchy Child A", parentID: root.id.uuidString, revision: 1)
    let grand = Todo(title: "Hierarchy Grandchild", parentID: childA.id.uuidString, revision: 1)
    let childB = Todo(title: "Hierarchy Child B", parentID: root.id.uuidString, revision: 1)
    _ = try! TaskAccess.create([root, childA, grand, childB])
    w.reload()
    w.expandSubtree(of: root.id)
    precondition(w.hasChildren(root.id) && w.hasChildren(childA.id) && !w.hasChildren(childB.id), "hasChildren reflects direct subtasks")

    // Non-recursive selection by default
    w.toggleSelection(root.id, in: w.visible)
    precondition(w.selection == [root.id], "Selecting parent must not implicitly select descendants")
    precondition(w.hasUnselectedDescendants(in: [root]), "Detects unselected descendants")

    // Select subtree includes parent + all descendants
    w.selectSubtree(of: [root])
    precondition(w.selection == [root.id, childA.id, grand.id, childB.id], "Select subtree selects full hierarchy")
    precondition(!w.hasUnselectedDescendants(in: [root]), "All descendants now selected")

    // Normalization collapses parent+descendant selection to root only for structural moves
    let normalized = normalizeTaskSelection(w.selectedTasks(), all: w.tasksByID)
    precondition(normalized.map(\.id) == [root.id], "Normalization yields subtree root only")

    // Collapsing root preserves selected descendants and reports hidden count
    w.setFold(root.id, collapsed: true)
    let visIDs = Set(w.visible.map(\.id))
    precondition(!visIDs.contains(childA.id) && !visIDs.contains(grand.id), "Collapsed descendants hidden from visible")
    precondition(w.selection == [root.id, childA.id, grand.id, childB.id], "Collapse preserves selection")
    precondition(w.hiddenSelectionCount(visibleIDs: visIDs) == 3, "Hidden selection count accurately tracks collapsed descendants")
    precondition(w.selectedTasks().count == 4, "selectedTasks retains hidden selected descendants")

    // Keyboard: Right expands, Left collapses, Option+Right/Left recursive, Space toggles in selection mode
    w.endSelection()
    w.selected = nil
    w.highlighted = root.id
    precondition(w.handleTaskKey("\u{f703}", "", []) && !w.folded.contains(root.id), "Right arrow expands collapsed parent")
    precondition(w.handleTaskKey("\u{f703}", "", []) && (w.highlighted == childA.id || w.highlighted == childB.id),
      "Right arrow on expanded parent navigates to first child")
    w.highlighted = root.id
    precondition(w.handleTaskKey("\u{f702}", "", [.option]) && w.folded.contains(root.id) && w.folded.contains(childA.id),
      "Option+Left collapses subtree recursively")
    precondition(w.handleTaskKey("\u{f703}", "", [.option]) && !w.folded.contains(root.id) && !w.folded.contains(childA.id),
      "Option+Right expands subtree recursively")
    w.highlighted = childB.id
    precondition(w.handleTaskKey("\u{f702}", "", []) && w.highlighted == root.id, "Left arrow on leaf navigates to parent")
    w.enterSelectionMode(selecting: root.id)
    w.highlighted = childB.id
    precondition(w.handleTaskKey(" ", " ", []) && w.selection.contains(childB.id), "Space toggles selection in selection mode")
    w.endSelection()

    // 4. Drag drop resolver aligns with TaskRowMetrics and rejects cycles
    let byID = w.tasksByID
    let dropSelf = TaskListDropResolver.resolve(
      draggedIDs: [root.id], targetRow: grand, targetDepth: 2, rowHeight: 34,
      location: CGPoint(x: TaskRowMetrics.outlineX(depth: 2), y: 24),
      allByID: byID, isManuallySorted: true, isGrouped: false, sectionID: nil
    )
    precondition(!dropSelf.isValid, "Rejects dropping ancestor into descendant")
    // Absolute x in a wide row must not nest without explicit dwell intent.
    let narrow = TaskListDropResolver.resolve(
      draggedIDs: [childB.id], targetRow: root, targetDepth: 0, rowHeight: 34,
      location: CGPoint(x: TaskRowMetrics.outlineX(depth: 0) + 200, y: 24),
      allByID: byID, isManuallySorted: true, isGrouped: false, sectionID: nil,
      intent: .ordinary
    )
    precondition(!narrow.isNestingIntoTarget, "Vertical movement alone preserves the target's hierarchy level")
    let dropNest = TaskListDropResolver.resolve(
      draggedIDs: [childB.id], targetRow: root, targetDepth: 0, rowHeight: 34,
      location: CGPoint(x: 0, y: 24),
      allByID: byID, isManuallySorted: true, isGrouped: false, sectionID: nil,
      intent: .appendChild(parentID: root.id)
    )
    precondition(dropNest.isValid && dropNest.isNestingIntoTarget && dropNest.targetParentID == root.id.uuidString,
      "Explicit dwell intent nests under the target")
    let keepNest = TaskListDropResolver.resolve(
      draggedIDs: [childB.id], targetRow: root, targetDepth: 0, rowHeight: 34,
      location: CGPoint(x: 0, y: 24),
      allByID: byID, isManuallySorted: true, isGrouped: false, sectionID: nil,
      intent: .appendChild(parentID: grand.id)
    )
    precondition(!keepNest.isValid, "Stale dwell cannot nest under another target")

    // 5. Flat vs nested view presentation rules (Section 10)
    w.browse(.today)
    precondition(w.isFlatSubtaskView, "Today view presents subtasks flat")
    w.browse(.upcoming)
    precondition(w.isFlatSubtaskView, "Upcoming view presents subtasks flat")
    w.browse(.inbox)
    precondition(!w.isFlatSubtaskView, "Inbox presents collapsible outline")
    w.browse(.all)
    precondition(!w.isFlatSubtaskView, "All tasks defaults to nested outline")
    w.nestSubtasksInList = false
    precondition(w.isFlatSubtaskView, "All tasks respects Flat subtask setting")
    w.nestSubtasksInList = true

    // 6. Temporary inline subtask creation in list (Section 8)
    w.browse(.inbox)
    w.setFold(root.id, collapsed: true)
    w.beginInlineSubtask(for: root)
    precondition(w.inlineSubtaskParentID == root.id && !w.folded.contains(root.id),
      "Inline subtask creation expands parent and activates inline row")
    let beforeInline = w.items.count
    precondition(w.commitInlineSubtask("Quick inline child", under: root), "Inline subtask commits")
    precondition(w.items.count == beforeInline + 1 && w.items.contains {
      $0.title == "Quick inline child" && $0.parentID == root.id.uuidString
    }, "Inline subtask persisted under parent")
    w.inlineSubtaskParentID = nil

    // Batch flags share the task command transaction; trashing a parent
    // detaches direct children in the same commit and undo entry.
    let batchParent = Todo(title: "Batch Parent", revision: 1)
    let batchChild = Todo(title: "Batch Child", parentID: batchParent.id.uuidString, revision: 1)
    let batchGrandchild = Todo(title: "Batch Grandchild", parentID: batchChild.id.uuidString, revision: 1)
    _ = try! TaskAccess.create([batchParent, batchChild, batchGrandchild])
    w.reload()
    func currentBatchRows() -> [Todo] {
      [batchParent, batchChild].compactMap { w.item($0.id) }
    }
    w.togglePinned(currentBatchRows())
    precondition(w.item(batchParent.id)?.pinned == true && w.item(batchChild.id)?.pinned == true,
      "Favorite applies one batch to every selected task")
    w.togglePinned(currentBatchRows())
    precondition(w.item(batchParent.id)?.pinned == false && w.item(batchChild.id)?.pinned == false,
      "Favorites toggle off in one batch")
    w.toggleSubscribed(currentBatchRows())
    precondition(w.item(batchParent.id)?.isSubscribed == false && w.item(batchChild.id)?.isSubscribed == false,
      "Subscription changes for the whole batch")
    w.toggleSubscribed(currentBatchRows())
    precondition(w.item(batchParent.id)?.isSubscribed == true && w.item(batchChild.id)?.isSubscribed == true,
      "Subscription restores for the whole batch")
    precondition(w.descendantIDs(of: [batchParent.id]) == [batchChild.id, batchGrandchild.id],
      "Hierarchy traversal uses one shared child index")
    precondition(w.change([w.item(batchParent.id)!], "trashDetachingChildren", confirmed: true),
      "Parent trash with children commits")
    precondition(w.item(batchParent.id)?.trashed == true && w.item(batchChild.id)?.parentID == nil
      && w.item(batchGrandchild.id)?.parentID == batchChild.id.uuidString,
      "Trashing parent detaches direct children and keeps grandchildren attached")
    w.reverseChange()
    precondition(w.item(batchParent.id)?.trashed == false
      && w.item(batchChild.id)?.parentID == batchParent.id.uuidString,
      "One undo restores parent and detached child")

    // Structural depth is independent of the active detail and visible rows.
    precondition(TaskListDropResolver.maximumMoveDepth == 6)
    var depthRows = [Todo(title: "Depth root", revision: 1)]
    for level in 1...6 {
      depthRows.append(Todo(title: "Depth \(level)", parentID: depthRows.last!.id.uuidString, revision: 1))
    }
    _ = try! TaskAccess.create(depthRows)
    w.reload()
    let deepest = depthRows[6]
    w.setFold(depthRows[0].id, collapsed: true)
    w.selected = deepest.id
    precondition(w.canAddSubtask(to: depthRows[5].id))
    precondition(!w.canAddSubtask(to: depthRows[5].id, additionalDepth: 1))
    precondition(!w.canAddSubtask(to: deepest.id))
    w.beginInlineSubtask(for: deepest)
    precondition(w.inlineSubtaskParentID == nil && !w.inlineSubtaskComposer.isPresented)
    precondition(!w.createQuickSubtasks(titles: ["Too deep"], parent: deepest))
    let actions = BoardCommands(w: w, row: deepest).menu(up: nil, down: nil)
    let childAction = actions.first { $0.title == "Add subtask" }
    var requestedEditor: TaskLinePriority?
    let menu = TaskMenuItem.menu(actions) { requestedEditor = $0 }
    precondition(menu.items.filter { $0.title == String(localized: "Complete") }.count == 1)
    precondition(menu.item(withTitle: "Properties")?.submenu?.item(withTitle: "Duration…") != nil)
    precondition(menu.item(withTitle: "Edit labels…")?.submenu == nil)
    precondition(menu.item(withTitle: "Move to…")?.submenu == nil)
    menu.performActionForItem(at: menu.indexOfItem(withTitle: "Edit labels…"))
    precondition(requestedEditor == .labels)
    let propertiesMenu = menu.item(withTitle: "Properties")!.submenu!
    propertiesMenu.performActionForItem(at: propertiesMenu.indexOfItem(withTitle: "Duration…"))
    precondition(requestedEditor == .estimate)
    precondition(childAction?.enabled == false && childAction?.disabledReason == TaskList.taskDepthHint)
    let blocked = Todo(title: "Rejected child", parentID: deepest.id.uuidString, revision: 1)
    let legacy = try! Storage.schedule(depthRows + [blocked], scope: "All", until: Date())
    precondition(legacy.projectionRoots == [blocked.id] && legacy.depth[blocked.id.uuidString] == 0)
    precondition(blocked.parentID == deepest.id.uuidString)
    do {
      _ = try TaskAccess.create([blocked])
      preconditionFailure("Direct storage creation bypassed the depth limit")
    } catch {
      guard let failure = (error as NSError).userInfo[NSUnderlyingErrorKey] as? HaruFailure,
        case .TaskDepth(_, 6) = failure else { fatalError("Unexpected error \(error)") }
    }
    w.reload()
    precondition(w.item(blocked.id) == nil)
    w.selected = nil
    w.setFold(depthRows[0].id, collapsed: false)

    let targets = Array(depthRows.prefix(2))
    let picker = BoardCommands(w: w, row: targets[0], targets: targets).editor(.labels)
    let labelName = "Multi-select picker"
    precondition(picker.testLabelSearch(labelName).first?.symbol == "plus")
    let colors = picker.testPick(0)
    precondition(colors.count == TagColor.quick.count + 2 && w.catalog.label(named: labelName) == nil)
    precondition(picker.testPick(0).first?.symbol == "plus")
    let choices = picker.testPick(0)
    picker.testPick(choices.firstIndex { $0.title == TagColor.blue.label }!)
    let label = w.catalog.label(named: labelName)!
    precondition(label.color == TagColor.blue.id)
    precondition(targets.allSatisfy { w.item($0.id)?.tagIDs?.contains(label.id) == true })
    precondition(picker.testLabelSearch(labelName.uppercased()).first?.selected == true)
    picker.testPick(0)
    precondition(targets.allSatisfy { w.item($0.id)?.tagIDs?.contains(label.id) != true })
    print("PASS label color selection, cancellation, duplicate detection and multi-task assignment")

    print("PASS subtask hierarchy metrics, disclosure, selection, keyboard, flat views, inline creation, and drop alignment")
  }

  @MainActor static func contextualSidebarTests(_ w: TaskList) {
    w.reload()
    while w.hasActiveFocus { w.finishFocus() }
    w.browse(.all)
    w.endSelection()
    w.selected = nil
    w.highlighted = nil

    let toolbar = PaneNavigationBar(w: w, owner: w)
    toolbar.frame = CGRect(x: 0, y: 0, width: 1024, height: 44)
    func hasSessionControl() -> Bool {
      toolbar.update()
      return toolbar.subviews.contains { !$0.isHidden && $0.accessibilityLabel() == "Manage focus session" }
    }
    precondition(!hasSessionControl(), "Idle toolbar has no timer")

    func focusCommand() -> PaletteItem? {
      TasksCommandProvider(w: w).sections(for: "focus").flatMap(\.items).first { $0.id == "tasks.focus" }
    }

    // 1. No selection -> .none, no prospective focus target
    precondition(w.contextualSelection == .none, "No selection yields .none")
    precondition(w.prospectiveFocusTarget == nil, "No selection yields nil focus target")

    w.requestFocus()
    precondition(!w.canOpenFocus && w.focusRequest == nil && focusCommand() == nil)

    // 2. Project context without task selection -> .project, no implicit focus target
    let project = w.catalog.groups(.project).first!
    w.browse(group: project.id)
    precondition(w.contextualSelection == .project(project.id), "Project view yields .project")
    precondition(w.prospectiveFocusTarget == nil, "Project overview yields independent focus")

    // 3. Create tasks A, B, C for selection and focus lifecycle checks
    let taskA = Todo(title: "Focus Target A", revision: 1, collectionID: project.id)
    let taskB = Todo(title: "Focus Target B", revision: 1, collectionID: project.id)
    let taskC = Todo(title: "Focus Target C", revision: 1, collectionID: project.id)
    _ = try! TaskAccess.create([taskA, taskB, taskC])
    w.reload()

    // Select task A -> idle focus target becomes A
    w.highlighted = taskA.id
    precondition(w.contextualSelection == .task(taskA.id), "Highlighted task yields .task(A)")
    precondition(w.prospectiveFocusTarget == taskA.id, "Idle focus target becomes A")

    precondition(focusCommand()?.title == "Start focus")

    // Switching selection does not switch Focus popover
    w.requestFocus()
    w.highlighted = taskB.id
    precondition(w.focusRequest == .startFromCollection(taskID: taskA.id), "Selection change preserves requested target")
    precondition(w.prospectiveFocusTarget == taskB.id, "Idle focus target becomes B")

    // Opened task takes precedence over stale list highlight
    w.highlighted = taskA.id
    w.selected = taskB.id
    precondition(w.contextualSelection == .task(taskB.id), "Opened task overrides stale highlight")
    precondition(w.prospectiveFocusTarget == taskB.id, "Opened task is prospective focus target")

    w.requestFocus()
    precondition(w.focusRequest == .start(taskID: taskB.id))
    let staleRequest = TaskList.FocusPresentationRequest.startFromCollection(taskID: taskA.id)
    if w.focusRequest == staleRequest { w.focusRequest = nil }
    precondition(w.focusRequest == .start(taskID: taskB.id), "Old anchor cannot dismiss a newer request")
    w.selected = taskA.id
    precondition(!w.startFocus(mode: .pomodoro, minutes: 25, target: UUID()), "Reject missing target")
    precondition(w.startFocus(mode: .pomodoro, minutes: 25, target: taskB.id), "Explicit target overrides selection")
    precondition(w.activeFocusTask?.id == taskB.id, "Active focus associated with B")

    precondition(hasSessionControl(), "Started task exposes the session controller")

    // Open task C -> session remains associated with B
    w.selected = taskC.id
    precondition(w.contextualSelection == .task(taskC.id), "Selection moved to C")
    precondition(w.activeFocusTask?.id == taskB.id, "Active focus remains associated with B")

    // Switch to Calendar and close sidebar -> session continues
    w.layout = .calendar
    w.focusRequest = nil
    w.rightSidebarVisible = false
    precondition(w.activeFocusTask?.id == taskB.id, "Closing sidebar does not interrupt focus")

    // Reopen Focus -> existing session restored
    w.requestFocus()
    precondition(w.focusRequest == .manageActiveSession)
    w.rightSidebarVisible = true
    precondition(w.activeFocusTask?.id == taskB.id, "Reopening Focus restores B session")

    // Finish session -> recorded against B, not C
    w.finishFocus()
    precondition(w.activeFocusTask == nil, "Focus stopped")
    precondition(!hasSessionControl(), "Finished session removes the controller")
    precondition(w.item(taskB.id)?.sessions?.count == 1, "Session recorded against B")
    precondition(w.item(taskC.id)?.sessions == nil, "No session recorded against C")

    // 4. Multi-selection -> .tasks, no implicit focus target
    w.selected = nil
    w.highlighted = nil
    w.enterSelectionMode(selecting: taskA.id)
    w.selection.insert(taskB.id)
    precondition(
      w.contextualSelection == .tasks([taskA.id, taskB.id]),
      "Multiple selection yields .tasks"
    )
    precondition(w.prospectiveFocusTarget == nil, "Multiple selection has no implicit focus target")

    w.focusRequest = nil
    w.requestFocus()
    precondition(!w.canOpenFocus && w.focusRequest == nil && focusCommand() == nil)

    // 5. Independent focus session when no single task is targeted
    let historyBefore = w.standaloneFocusHistory.count
    precondition(w.startFocus(mode: .countdown, minutes: 15), "Start independent focus")
    precondition(w.standaloneFocus != nil && w.activeFocusTask == nil, "Independent focus active")
    precondition(hasSessionControl(), "Standalone sessions retain a controller")
    w.requestFocus()
    precondition(w.canOpenFocus && w.focusRequest == .manageActiveSession)
    precondition(focusCommand()?.title == "Open focus session")
    let originalEnd = w.standaloneFocus!.endDate!
    let pause = Date()
    w.toggleFocusPause(at: pause)
    precondition(w.focusPausedAt == pause)
    w.toggleFocusPause(at: pause.addingTimeInterval(10))
    precondition(w.standaloneFocus!.endDate == originalEnd.addingTimeInterval(10))
    w.endSelection()
    w.selected = taskC.id
    precondition(
      w.standaloneFocus != nil && w.activeFocusTask == nil,
      "Navigating during independent focus does not bind to C"
    )
    w.finishFocus()
    precondition(w.standaloneFocus == nil, "Independent focus finished")
    precondition(
      w.standaloneFocusHistory.count >= historyBefore,
      "Independent focus history preserved"
    )
    w.focusRequest = nil
    w.browse(.inbox)
    w.openComposer()
    let bytes = Data("draft attachment".utf8)
    w.composer.draft.title = "Attached during creation"
    w.composer.draft.files = ["sample.txt": bytes]
    precondition(w.composer.submit(in: w))
    let attached = w.items.first { $0.title == "Attached during creation" }!
    let file = attached.attachments!.values.first!
    precondition(attached.embeds?.first?.id == file.id)
    precondition((try? w.file(file.key, for: attached.id)) == bytes)
    let draftEditor = DraftEditor()
    draftEditor.owner.view.string = "Before\nAfter"
    draftEditor.owner.view.setSelectedRange(NSRange(location: 7, length: 0))
    draftEditor.attach(bytes, name: "between.txt", w: w)
    let draftBody = draftEditor.owner.view.string
    let offsets = draftEditor.owner.view.currentEmbeds().map { DocumentEmbed(offset: $0.0, id: $0.1) }
    let (rich, files) = draftEditor.projection(offsets)
    precondition(offsets.first?.offset == 7 && draftBody.hasSuffix("After"))
    w.openComposer()
    w.composer.draft.title = "Embedded between paragraphs"
    w.composer.draft.description = draftBody
    w.composer.draft.media = rich
    w.composer.draft.files = files
    precondition(w.composer.submit(in: w))
    let positioned = w.items.first { $0.title == "Embedded between paragraphs" }!
    precondition(positioned.embeds == offsets && positioned.body == draftBody)
    precondition(w.addComment(draftBody, to: positioned, files: files!, media: rich))
    let embeddedComment = w.item(positioned.id)!.comments!.last!
    let commentID = embeddedComment.attachmentIDs!.first!
    precondition(commentID != offsets.first!.id)
    precondition(embeddedComment.embeds == [DocumentEmbed(offset: 7, id: commentID)])
    w.deleteAttachment(commentID, from: positioned.id)
    let afterRemoval = w.item(positioned.id)!
    precondition(afterRemoval.comments?.last?.body == draftBody.replacingOccurrences(of: "\u{FFFC}", with: ""))
    precondition(afterRemoval.comments?.last?.embeds == nil && afterRemoval.embeds == offsets)
    var list = CollectionRecord(kind: .project, planning: ProjectPlan(), name: "Description media")
    list.planning?.summary = draftBody
    list.attachments = rich?.records
    list.summaryEmbeds = offsets
    precondition(w.saveGroup(list, media: [file.key: bytes]), w.error ?? "List media save")
    let reopened = TaskList().catalog.activeGroup(list.id)!
    precondition(reopened.planning?.summary == draftBody && reopened.summaryEmbeds == offsets)
    precondition(reopened.attachments?.values.first?.key == file.key)
    w.toggleSplit()
    precondition(w.secondPane!.addComment("", to: attached, files: ["second.txt": bytes]))
    let updated = w.item(attached.id)!
    let comment = updated.comments!.last!
    let id = comment.attachmentIDs!.first!
    precondition(updated.attachments?[id]?.key == file.key && id != file.id)
    w.deleteComment(comment.id, from: updated)
    precondition(w.secondPane!.item(attached.id)?.attachments?.count == 1)
    let targetDay = Calendar.current.startOfDay(for: Date())
    var move = TaskMoveSpec()
    move.schedule = .set(targetDay)
    let destination = w.secondPane!
    let dropped = destination.droppedTasks(from: [attached.referenceText])
    precondition(destination.commitTaskMove(dropped, spec: move, actionLabel: "schedule"))
    precondition(w.item(attached.id)?.scheduledStart == targetDay && w.item(attached.id)?.title == attached.title)
    w.toggleSplit()
    print("PASS contextual selection, pane sharing, attachments and focus session lifecycle")
  }
  @MainActor static func automationTests(_ w: TaskList) async throws {
    var plan = ProjectPlan()
    plan.automations = [
      ProjectRule(trigger: "githubMerged", actions: [TaskRuleAction(kind: "complete")]),
      ProjectRule(
        trigger: "unblocked",
        actions: [TaskRuleAction(kind: "pin"), TaskRuleAction(kind: "priority", priority: 3)]),
      ProjectRule(
        trigger: "priority", minimumPriority: 3, actions: [TaskRuleAction(kind: "focus")]),
      ProjectRule(trigger: "deadline", actions: [TaskRuleAction(kind: "pin")]),
    ]
    let group = CollectionRecord(kind: .project, planning: plan, name: "Release rules")
    precondition(w.saveGroup(group))
    let link = "https://github.com/example/project/pull/24"
    let pr = Todo(
      title: "Merge", githubURL: link, githubWatch: true, revision: 1, collectionID: group.id)
    let next = Todo(
      title: "Publish", dependencies: [pr.id.uuidString], revision: 1, collectionID: group.id)
    _ = try TaskAccess.create([pr, next])
    w.reload()
    let watcher = GitHubWatcher()
    let merged = GitHubReference.Result(
      title: "Ready", state: "closed", merged: true, state_reason: nil)
    await watcher.refresh(w) { ref, _ in
      precondition(ref.url.absoluteString == link)
      return (merged, "test-etag")
    }
    precondition(
      w.item(pr.id)?.completed != nil && w.item(pr.id)?.githubState == "merged",
      w.error ?? watcher.errors[pr.id] ?? "No merge")
    precondition(
      w.item(next.id)?.pinned == true && w.item(next.id)?.priority == 3
        && w.item(next.id)?.focusStart == nil)
    w.reverseChange()
    precondition(w.item(pr.id)?.completed == nil && w.item(next.id)?.pinned == false)
    precondition(w.item(pr.id)?.githubState == "merged")
    let revision = w.item(pr.id)!.revision
    let another = GitHubWatcher()
    await another.refresh(w) { _, _ in (merged, "test-etag") }
    precondition(w.item(pr.id)?.revision == revision && w.item(pr.id)?.completed == nil)
    let old = w.item(pr.id)!
    w.update(old.id) { $0.githubURL = "https://github.com/example/project/pull/25" }
    precondition(!watcher.accept("merged", for: old, in: w))
    precondition(w.item(pr.id)?.githubWatch == nil && w.item(pr.id)?.githubState == nil)
    w.update(next.id) { $0.taskDate = TaskDate(.now) }
    precondition(w.item(next.id)?.pinned == true)
    precondition(w.change([w.item(next.id)!], "priority", .number(3)))
    precondition(w.item(next.id)?.focusStart != nil)
    print("PASS GitHub polling, action cascade, undo, replay, stale response and edited properties")
  }

  @MainActor static func unifiedListSystemTests(_ w: TaskList) {
    // 1. Create a 4-level hierarchy and verify 5th level is rejected
    guard let l1 = w.createList(named: "Personal life", icon: "house", color: "blue"),
      let l2 = w.createList(named: "Housekeeping", parentID: l1.id),
      let l3 = w.createList(named: "Kitchen", parentID: l2.id),
      let l4 = w.createList(named: "Pantry", parentID: l3.id)
    else {
      preconditionFailure("Expected 4-level list creation to succeed: \(w.error ?? "")")
    }
    precondition(w.catalog.listDepth(of: l1.id) == 1, "Root depth is 1")
    precondition(w.catalog.listDepth(of: l4.id) == 4, "4th level depth is 4")
    precondition(!w.catalog.canCreateChildList(under: l4.id), "Cannot create 5th level")
    precondition(w.createList(named: "Too deep", parentID: l4.id) == nil, "5th level rejected")

    // 2. Newly created lists have unset optional management metadata
    precondition(l2.planning?.status == nil, "New list status is unset")
    precondition(l2.planning?.health == nil, "New list health is unset")
    precondition(l2.planning?.priority == nil, "New list priority is unset")

    // 3. Parent lists accept direct tasks AND aggregate descendant tasks without duplicating
    let directTask = Todo(title: "Renew passport", revision: 1, collectionID: l1.id)
    let childTask = Todo(title: "Do laundry", estimate: 30, revision: 1, collectionID: l2.id)
    let doneChildTask = Todo(title: "Clean sink", completed: Date(), revision: 1, collectionID: l3.id)
    _ = try! TaskAccess.create([directTask, childTask, doneChildTask])
    w.reload()

    w.browse(group: l1.id)
    precondition(w.layout == .list, "New list opens in List layout")
    precondition(w.includeSublists == true, "Parent defaults to include sublists")
    precondition(
      w.visible.contains(where: { $0.id == directTask.id })
        && w.visible.contains(where: { $0.id == childTask.id }),
      "Parent list shows direct and descendant open tasks"
    )
    precondition(w.sections.count >= 2, "Parent groups descendant tasks by owning list")

    w.includeSublists = false
    precondition(
      w.visible.contains(where: { $0.id == directTask.id })
        && !w.visible.contains(where: { $0.id == childTask.id }),
      "This list only hides descendant tasks"
    )
    w.includeSublists = true

    // 4. Recursive summary combines task counts (not averaged percentages)
    let summary = w.listSummary(for: l1.id, includeDescendants: true)
    precondition(summary.openCount == 2 && summary.completedCount == 1 && summary.totalCount == 3)
    precondition(summary.openDuration == 30 && summary.estimatedOpenCount == 1 && summary.unestimatedOpenCount == 1)

    // 5. Remembered per-list local layout
    w.layout = .board
    w.listProperties = []
    w.boardProperties = [.date, .labels, .created]
    w.boardGrouping = "Priority"
    w.hiddenBoardColumnIDs.insert("0")
    w.boardGrouping = "Tag"
    precondition(w.hiddenBoardColumnIDs.isEmpty)
    w.hiddenBoardColumnIDs.insert("")
    w.browse(group: l2.id)
    precondition(w.hiddenBoardColumnIDs.isEmpty)
    precondition(w.layout == .list, "Sibling list stays in List layout")
    precondition(w.listProperties == Set<TaskPropertyKey>.defaultList.union([.effort, .milestone]))
    precondition(w.boardProperties == .defaultBoard)
    w.browse(group: l1.id)
    precondition(w.layout == .board, "Parent list remembers Board layout")

    precondition(w.listProperties.isEmpty)
    precondition(w.boardProperties == [.date, .labels, .created],
      "Legacy planned/due visibility migrates to the unified Date property")
    precondition(w.hiddenBoardColumnIDs == [""])
    w.hiddenBoardColumnIDs.remove("")
    precondition(w.hiddenBoardColumnIDs.isEmpty)
    w.boardGrouping = "Priority"
    precondition(w.hiddenBoardColumnIDs == ["0"])

    // Renaming preserves the issuing list and its task numbers.
    var named = w.catalog.activeGroup(l1.id)!
    named.identifierPrefixes = ["PL"]
    named.showIdentifiers = true
    precondition(w.saveGroup(named), "Enable task IDs")
    let numbered = w.item(directTask.id)!
    precondition(w.catalog.identifier(for: numbered, inList: true) == "PL-1")
    named = w.catalog.activeGroup(l1.id)!
    precondition(!w.renameProject(named, to: "  "))
    precondition(w.renameProject(named, to: "  Personal  "))
    named = w.catalog.activeGroup(l1.id)!
    precondition(named.name == "Personal" && named.icon == "house")
    named.showIdentifiers = false
    precondition(w.saveGroup(named), "Hide task IDs")
    precondition(w.catalog.identifier(for: numbered, inList: true) == nil)
    precondition(w.catalog.identifier(for: numbered) == "PL-1")

    // 6. Archive parent with promoteChildren preserves children under parent's parent
    if let liveL2 = w.catalog.activeGroup(l2.id) {
      precondition(w.archiveProject(liveL2, disposition: "promoteChildren"), "Archive with promoteChildren")
      precondition(l2.created != nil && w.catalog.anyGroup(l2.id)?.created == l2.created)
      precondition(w.catalog.activeGroup(l2.id) == nil, "Archived list hidden from active catalog")
      precondition(w.catalog.activeGroup(l3.id)?.parentID == l1.id, "Child promoted to grandparent")
    }
    print("PASS unified list system hierarchy, optional metadata, aggregation and lifecycle")
  }

  static func checkLinks() {
    let pull = GitHubReference("https://github.com/example/project/pull/16?query=hidden#comment")
    precondition(
      pull?.endpoint.absoluteString == "https://api.github.com/repos/example/project/pulls/16")
    precondition(GitHubReference("https://github.com.evil.invalid/example/project/pull/16") == nil)
    precondition(GitHubReference("https://user:token@github.com/example/project/issues/16") == nil)
    precondition(
      !GitHubReference.Result(title: "Test", state: "closed", merged: false, state_reason: nil)
        .resolved)
  }
  @MainActor static func renderDisplay(_ w: TaskList, layout: TaskLayout, name: String) async throws {
    let original = w.layout
    defer { w.layout = original }
    w.layout = layout
    let controller = TaskDisplayController(send: w.applyDisplay)
    controller.apply(TaskDisplayConfiguration(w), animated: false)
    let size = controller.measure(maxHeight: 800)
    try await renderNative(controller.view, width: size.width, height: size.height, name: name, dark: true)
  }

  @MainActor static func renderBoard(_ w: TaskList, width: CGFloat,
    height: CGFloat, name: String, dark: Bool = false) async throws {
    let board = BoardRoot(w: w, open: { _ in })
    board.setFrameSize(CGSize(width: width, height: height))
    board.update(open: { _ in }, active: true,
      style: BoardStyle(dark: dark, paper: HaruColors.surfaceBase))
    try await renderNative(board, width: width, height: height, name: name, dark: dark)
  }

  @MainActor static func renderNative(_ host: NSView, width: CGFloat, height: CGFloat, name: String,
    dark: Bool?, beforeCapture: ((NSView) -> Void)? = nil) async throws {
    let rect = NSRect(x: 0, y: 0, width: width, height: height)
    host.frame = rect
    let window = NSWindow(
      contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
    if let dark { window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua) }
    window.contentView = host
    window.display()
    let graphCapture = ["graph", "backlinks", "dependencies", "task-connections"].contains(name)
    try await Task.sleep(for: .milliseconds(graphCapture ? 1200 : 400))
    host.layoutSubtreeIfNeeded()
    beforeCapture?(host)
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width),
      pixelsHigh: Int(host.bounds.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = host.bounds.size
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: "build/workflow-" + name + ".png"))
  }
}

@MainActor private final class CompletionUndoHost: NSObject {
  var text: String
  var selection: NSRange

  init(text: String) {
    self.text = text
    self.selection = NSRange(location: text.utf16.count, length: 0)
  }

  func replace(_ range: NSRange, _ replacement: String, undo: UndoManager?) -> Bool {
    let ns = text as NSString
    guard range.location != NSNotFound, NSMaxRange(range) <= ns.length else { return false }
    let removed = ns.substring(with: range)
    text = ns.replacingCharacters(in: range, with: replacement)
    selection = NSRange(location: range.location + (replacement as NSString).length, length: 0)
    if let undo {
      let inserted = NSRange(location: range.location, length: (replacement as NSString).length)
      undo.registerUndo(withTarget: self) { host in
        _ = host.replace(inserted, removed, undo: nil)
        undo.registerUndo(withTarget: host) { host in
          _ = host.replace(range, replacement, undo: nil)
        }
      }
    }
    return true
  }
}

@MainActor private func checkDescriptionHeight(_ library: TaskList) {
  func height(_ text: String, width: CGFloat) -> (EditorOwner, WritingView, CGFloat) {
    let owner = EditorOwner()
    let editor = WritingView(
      view: owner.view, bodyText: text, focus: false, fitsContent: true,
      library: library, record: UUID(), presenter: owner.presenter)
    editor.frame = NSRect(x: 0, y: 0, width: width, height: 100)
    editor.layoutSubtreeIfNeeded()
    return (owner, editor, editor.measure(width: width)?.height ?? editor.intrinsicContentSize.height)
  }
  let (emptyOwner, emptyEditor, emptyHeight) = height("", width: 480)
  let (singleOwner, singleEditor, singleLineHeight) = height("lskjdsd", width: 480)
  precondition(
    emptyHeight == singleLineHeight,
    "Typing the first line must not shift the description height (\(emptyHeight) vs \(singleLineHeight))"
  )
  withExtendedLifetime((emptyOwner, emptyEditor, singleOwner, singleEditor)) {}

  let text = String(repeating: "A long task description with **formatted text**. ", count: 120)
  let (owner, editor, wide) = height(text, width: 640)
  precondition(wide > 28 * 24, "Long descriptions must grow beyond the old height limit")
  precondition(owner.view.enclosingScrollView?.hasVerticalScroller == false)
  let (narrowOwner, narrowEditor, narrow) = height(text, width: 320)
  withExtendedLifetime((owner, editor, narrowOwner, narrowEditor)) {}
  precondition(narrow > wide, "Description must grow as lines wrap (\(narrow) vs \(wide))")
}

@MainActor private func benchmarkPaste(_ editor: ListTextView, _ window: NSWindow,
                                      sizes: [Int], paste: (String) -> Void) async throws {
  for n in sizes {
    editor.loadRich("", runs: [], embeds: [])
    let graph = n == 0
      ? "flowchart LR\n A-->B\n" + String(repeating:"%% padding 0123456789\n",count:44000)
      : "flowchart TD\n" + (1..<n).map { "N\(($0-1)/2)-->N\($0)" }.joined(separator:"\n")
    let source = n == 0 ? "```mermaid\n" + graph + "\n```" : graph
    let start = ProcessInfo.processInfo.systemUptime
    paste(source)
    let pasted = ProcessInfo.processInfo.systemUptime
    precondition(editor.string == "\u{fffc}")
    var lags = [Double]()
    var last = pasted
    var editMax = 0.0, resumeMax = 0.0, first = 0.0
    var peakIndex = 0
    while InlineObjects.vector(in:editor.textStorage!,at:0) == nil {
      precondition(ProcessInfo.processInfo.systemUptime - pasted < 65)
      let undo = editor.undoManager!
      undo.beginUndoGrouping()
      editor.insertText("x", replacementRange:editor.selectedRange())
      undo.endUndoGrouping()
      editor.layoutSubtreeIfNeeded()
      let edited = ProcessInfo.processInfo.systemUptime
      if lags.isEmpty { first = (edited - last)*1000 }
      editMax = max(editMax,(edited-last)*1000)
      try await Task.sleep(for:.milliseconds(8))
      let now = ProcessInfo.processInfo.systemUptime
      resumeMax = max(resumeMax,(now-edited)*1000)
      if lags.isEmpty || now-last > lags[peakIndex]/1000 { peakIndex = lags.count }
      lags.append((now-last)*1000)
      last = now
    }
    precondition(editor.string == "\u{fffc}" + String(repeating:"x",count:lags.count))
    let stored = RichDocument.runs(in:editor.textStorage!).first { $0.kind == "payload" }!
    let decoded = try JSONDecoder().decode(String.self,from:Data(stored.value.utf8))
    precondition(decoded == graph)
    if n == 5000 && sizes.count > 1 {
      let preview = DiagramViewer.page(InlineObjects.vector(in:editor.textStorage!,at:0)!)
      preview.frame = NSRect(x:0,y:0,width:800,height:600)
      window.contentView?.addSubview(preview)
      var zoomed = false
      for _ in 0..<200 {
        try await Task.sleep(for:.milliseconds(50))
        if let result = try? await preview.evaluateJavaScript("""
          (() => { const img = document.querySelector("img");
            if (!img || !img.complete || !img.naturalWidth) return false;
            const before = img.width;
            document.querySelectorAll("button")[2].click();
            return img.width > before;
          })()
          """) as? Bool, result { zoomed = true; break }
      }
      preview.removeFromSuperview()
      precondition(zoomed, "Missing vector zoom")
      print("PASS zoomed 5000-node SVG")
    }
    lags.sort()
    print(String(format:"EDITOR nodes=%d bytes=%d paste=%.1fms ready=%.1fms ticks=%d p95=%.1fms max=%.1fms first=%.1fms editMax=%.1fms resumeMax=%.1fms peakIndex=%d",
      n,graph.utf8.count,(pasted-start)*1000,(last-start)*1000,lags.count,lags[lags.count*95/100],lags.last!,first,editMax,resumeMax,peakIndex))
    fflush(stdout)
  }
}

@MainActor private func checkOfflineObjects(_ editor: ListTextView, _ window: NSWindow) async throws {
  let header = "---\ntitle: Publishing\nconfig:\n  theme: forest\n---\n"
  let directive = "%%{init: {\n  'flowchart': {'rankSpacing': 65}\n}}%%\n"
  precondition(!RichDocument.isMermaid(header + "This is a note"))
  precondition(!RichDocument.isMermaid("---\ntitle: Draft\ngraph LR; A-->B;"))
  precondition(RichDocument.prefersRendererSource(directive + "graph LR; A-->B;"))
  precondition(RichDocument.isMermaid((header + "sequenceDiagram\n A->>B: Hi").replacingOccurrences(of: "\n", with: "\r\n")))
  let chart = header + directive + "flowchart LR\n  A[Draft] --> B{Review}\n  B -->|Approved| C[Publish]\n  B -->|Revise| A"
  let formula = #"\sum_{k=1}^{n} k^2 = \frac{n(n+1)(2n+1)}{6}"#
  let fence = "```mermaid\n\(chart)\n```"
  let mixed = "**Publishing**\n\n\(fence)\n\n**Sum of squares**\n\n$$\(formula)$$"
  func paste(_ source: String) {
    let undo = editor.undoManager!
    undo.beginUndoGrouping()
    defer { undo.endUndoGrouping() }
    let item = NSPasteboardItem()
    item.setString(source, forType: .string)
    editor.pasteText(source, from: item)
  }
  func attachments() -> [NSTextAttachment] {
    var objects = [NSTextAttachment]()
    let storage = editor.textStorage!
    storage.enumerateAttribute(.attachment, in: NSRange(location:0, length:storage.length)) { value,_,_ in
      if let object = value as? NSTextAttachment { objects.append(object) }
    }
    return objects
  }
  precondition(RichDocument.pasted("graph theory is useful").body == "graph theory is useful")
  precondition(RichDocument.pasted("```swift\n\(chart)\n```").body.contains(chart))
  precondition(RichDocument.pasted("```math\n\(formula)\n```").body == "\u{fffc}")
  precondition(RichDocument.pasted("sequenceDiagram\n A->>B: Hello").body == "\u{fffc}")
  editor.loadRich("", runs: [], embeds: [])
  window.contentView = editor
  window.setContentSize(NSSize(width: 560,height: 410))
  editor.appearance = NSAppearance(named:.aqua)
  editor.drawsBackground = false
  editor.textContainer?.widthTracksTextView = true
  paste("graph TD; X-->Y;")
  precondition(editor.string == "\u{fffc}")
  try await Task.sleep(for:.milliseconds(20))
  editor.undoManager!.undo()
  precondition(editor.string.isEmpty && attachments().isEmpty)
  editor.loadRich("", runs: [], embeds: [])
  paste(chart)
  precondition(editor.string == "\u{fffc}")
  editor.setSelectedRange(NSRange(location:1,length:0))
  paste(" followed by text")
  precondition(editor.string == "\u{fffc} followed by text")
  editor.loadRich("", runs: [], embeds: [])
  paste(mixed)
  let original = editor.string
  let runs = RichDocument.runs(in: editor.textStorage!)
  let payloads = try runs.filter { $0.kind == "payload" }.map {
    try JSONDecoder().decode(String.self, from:Data($0.value.utf8))
  }
  precondition(payloads == [chart, formula], "Missing source \(payloads), \(original)")
  let previews = attachments().map { $0.image }
  precondition(previews.count == 2)
  editor.setSelectedRange(NSRange(location: 0, length: 0))
  paste("🌱 ")
  for _ in 0..<800 {
    let now = attachments()
    if now.count == 2 && now[0].image !== previews[0] && now[1].image !== previews[1] { break }
    try await Task.sleep(for: .milliseconds(50))
  }
  let now = attachments()
  precondition(now.count == 2 && now[0].image !== previews[0] && now[1].image !== previews[1])
  precondition(now[0].bounds.height > 60 && now[1].bounds.height > 28)
  precondition(editor.string == "🌱 " + original && editor.selectedRange().location == 3)
  if ProcessInfo.processInfo.environment["HARU_RENDER"] == "1" {
    editor.layoutSubtreeIfNeeded()
    if let rep = editor.bitmapImageRepForCachingDisplay(in: editor.bounds) {
      editor.cacheDisplay(in:editor.bounds,to:rep)
      try rep.representation(using:.png,properties:[:])?.write(to: URL(fileURLWithPath:"build/workflow-offline.png"))
    }
  }
  precondition(InlineObjects.vector(in: editor.textStorage!, at:(editor.string as NSString).range(of:"\u{fffc}").location) != nil)
  if ProcessInfo.processInfo.environment["HARU_DIAGRAM_BENCH"] == "1" {
    try await benchmarkPaste(editor, window, sizes:[100, 500, 1000, 2500, 5000, 0], paste:paste)
  }
  editor.loadRich("", runs: [], embeds: [])
  editor.loadRich(original, runs:runs, embeds:[])
  precondition(RichDocument.runs(in:editor.textStorage!) == runs && attachments().count == 2)
  window.contentView = nil
  print("PASS offline Mermaid and MathJax, deferred rendering, stale attachment, Unicode edit, reload")
}

@MainActor private func checkDocumentEditing() async throws {
  let base = NSFont.systemFont(ofSize: 16)
  let view = NativeTextSystem.makeEditor()
  view.baseFont = base
  for (text, expected) in [
    ("- [x] emacs is awesome", 1), ("- [ ] a\n  - [X] b", 2),
    ("* [x] 한국어 👩🏽‍💻", 1), ("+ [ ] **bold**", 1), ("> - [x] done", 1),
    ("- [x] one\r\n- [ ] two", 2), ("1. [ ] ordered", 1),
    ("`- [x] inline`", 0), ("```\n- [x] code\n```", 0),
    ("- [x]no space", 0), ("\\- [x] literal", 0), ("[x](https://example.org)", 0)
  ] {
    view.string = text
    view.refreshFormatting()
    var checks = [Int]()
    view.textStorage!.enumerateAttribute(Formatting.checkMarker, in: NSRange(location: 0, length: text.utf16.count)) {
      value, range, _ in if value != nil { checks.append(range.location) }
    }
    precondition(checks.count == expected, "Checklist parsing \(text) got \(checks)")
    for index in checks {
      precondition(view.textStorage!.attribute(Formatting.linkIcon, at: index, effectiveRange: nil) != nil)
      precondition(view.toggleCheck(at: index))
      precondition(view.string.utf16.count == text.utf16.count && view.string != text)
      view.string = text
      view.refreshFormatting()
    }
  }
  let checklist = "- [ ] =={green}Verify==\nBefore\n"
  view.string = checklist
  view.refreshFormatting()
  let line = (checklist as NSString).lineRange(for: NSRange(location: 0, length: 0))
  let bold = WritingAction.inline[0]
  let storage = view.textStorage!
  let snapshot = NSAttributedString(attributedString: storage)
  for i in 0..<200 {
    view.setSelectedRange(NSRange(location: i % storage.length, length: 0))
    view.updateMarkers(focused: true)
  }
  precondition(storage.isEqual(to: snapshot))
  precondition(bold.inlineEdit(in: storage, selection: line)?.body == "- [ ] =={green}**Verify**==\nBefore\n")
  precondition(bold.inlineEdit(in: storage, selection: NSRange(location: 0, length: storage.length)) == nil)
  if ProcessInfo.processInfo.environment["HARU_RENDER"] != nil {
    let window = NSWindow(contentRect: NSRect(x: -3000, y: 100, width: 600, height: 300),
                          styleMask: .borderless, backing: .buffered, defer: false)
    let scroll = WritingScrollView(frame: NSRect(x: 20, y: 90, width: 560, height: 90))
    window.contentView!.addSubview(scroll)
    view.frame = scroll.bounds
    scroll.documentView = view
    window.display()
    precondition(window.makeFirstResponder(view))
    view.setSelectedRange((checklist as NSString).range(of: "Verify"))
    scroll.refreshSelection()
    try await Task.sleep(for: .milliseconds(300))
    guard let panel = window.childWindows?.first, let host = panel.contentView else {
      preconditionFailure("Selection did not show a formatting panel")
    }
    precondition(panel.frame.width > 220 && panel.frame.height == 34 && window.firstResponder === view)
    host.layoutSubtreeIfNeeded()
    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: "build/workflow-selection-toolbar.png"))
    view.setSelectedRange(NSRange(location: 0, length: 0))
    scroll.refreshSelection()
    precondition(panel.parent == nil && !panel.isVisible && view.string == checklist)
    scroll.documentView = nil
    window.orderOut(nil)

    // Verify fitsContent WritingScrollView nested inside an ancestor NSScrollView:
    // the floating bar must stay glued to the selected text as the ancestor scrolls,
    // hide when scrolled out of the scroll viewport, and reappear when scrolled back.
    let nestedWindow = NSWindow(contentRect: NSRect(x: -3000, y: 100, width: 600, height: 320),
                                styleMask: .borderless, backing: .buffered, defer: false)
    let outerScroll = NSScrollView(frame: NSRect(x: 20, y: 20, width: 560, height: 240))
    outerScroll.hasVerticalScroller = true
    let outerDoc = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 900))
    let innerScroll = WritingScrollView(frame: NSRect(x: 0, y: 500, width: 560, height: 220))
    innerScroll.hasVerticalScroller = false
    let nestedEditor = NativeTextSystem.makeEditor()
    nestedEditor.baseFont = view.baseFont
    nestedEditor.isRichText = true
    nestedEditor.isEditable = true
    nestedEditor.frame = innerScroll.bounds
    nestedEditor.loadRich("Line one\nTarget selection here\nLine three\n", runs: nil, embeds: [])
    innerScroll.documentView = nestedEditor
    outerDoc.addSubview(innerScroll)
    outerScroll.documentView = outerDoc
    nestedWindow.contentView!.addSubview(outerScroll)
    // Scroll so innerScroll (y=500..720 in non-flipped outerDoc) is centered in outerScroll (height=240).
    outerScroll.contentView.scroll(to: NSPoint(x: 0, y: 520))
    outerScroll.reflectScrolledClipView(outerScroll.contentView)
    nestedWindow.display()
    precondition(nestedWindow.makeFirstResponder(nestedEditor))
    let targetRange = (nestedEditor.string as NSString).range(of: "Target selection")
    nestedEditor.setSelectedRange(targetRange)
    innerScroll.finishMouseSelection()
    guard let nestedPanel = nestedWindow.childWindows?.first else {
      preconditionFailure("Nested fitsContent selection did not show formatting panel on mouse up")
    }
    let initialY = nestedPanel.frame.origin.y
    // In non-flipped outerDoc (innerScroll at y=500..720), increasing clip origin.y from 520 to 560
    // shifts content DOWN by 40pt in screen coords while keeping room above Line 2 inside outerScroll.
    outerScroll.contentView.scroll(to: NSPoint(x: 0, y: 560))
    outerScroll.reflectScrolledClipView(outerScroll.contentView)
    let scrolledY = nestedPanel.frame.origin.y
    precondition(abs((initialY - scrolledY) - 40) < 4,
      "Expected bar to stick to selected text during ancestor scroll (delta=\(initialY - scrolledY))")
    // Scroll selected text completely out of viewport: bar must hide rather than float over unrelated text.
    outerScroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
    outerScroll.reflectScrolledClipView(outerScroll.contentView)
    precondition(nestedPanel.parent == nil && !nestedPanel.isVisible,
      "Bar remained visible after selected text scrolled out of viewport")
    // Scroll back into view: bar must reappear on top of the selected text.
    outerScroll.contentView.scroll(to: NSPoint(x: 0, y: 520))
    outerScroll.reflectScrolledClipView(outerScroll.contentView)
    precondition(nestedPanel.parent === nestedWindow && nestedPanel.isVisible,
      "Bar did not reappear when selected text scrolled back into viewport")
    innerScroll.dismissPalette(reason: "testCleanup")
    innerScroll.documentView = nil
    nestedWindow.orderOut(nil)
  }
  print("PASS stable selection and checklist formatting boundaries")
  let editor = NativeTextSystem.makeEditor()
  editor.baseFont = view.baseFont
  editor.isRichText = true
  editor.allowsUndo = true
  editor.loadRich(checklist, runs: nil, embeds: [])
  let visible = "☐ Verify\nBefore\n"
  let logical = { HaruBlockSentinel.logicalString(of: editor.textStorage!) }
  precondition(logical() == visible)
  let expected = RichDocument.runs(in: editor.textStorage!)
  precondition(expected.first?.value == "green")
  for i in 0..<300 {
    editor.setSelectedRange(NSRange(location: i % editor.textStorage!.length, length: 0))
    editor.updateMarkers(focused: true)
  }
  precondition(logical() == visible && RichDocument.runs(in: editor.textStorage!) == expected)
  editor.setSelectedRange((visible as NSString).range(of: "Verify"))
  editor.applyStyle(bold)
  precondition(logical() == visible && RichDocument.runs(in: editor.textStorage!).count == 2)
  precondition(editor.toggleCheck(at: 0) && editor.string.hasPrefix("☑ "))
  editor.loadRich("", runs: [], embeds: [])
  for c in "**bold**" {
    editor.insertText(String(c), replacementRange: editor.selectedRange())
  }
  precondition(logical() == "bold" && RichDocument.runs(in: editor.textStorage!).first?.kind == "bold", editor.string)
  precondition(RichDocument.runs(in: editor.textStorage!).count == 1, "Typing inherited an earlier document’s marks")
  let clip = Formatting.clipboardItem(editor.textStorage!)
  editor.loadRich("🌱 ", runs: [], embeds: [])
  editor.setSelectedRange(NSRange(location: 3, length: 0))
  editor.pasteText("bold", from: clip)
  precondition(logical() == "🌱 bold" && RichDocument.runs(in: editor.textStorage!).first?.start == 3)
  let native = NSWindow(contentRect: NSRect(x: -3000, y: 100, width: 500, height: 200),
                        styleMask: .borderless, backing: .buffered, defer: false)
  native.contentView = editor
  precondition(native.makeFirstResponder(editor))
  editor.setSelectedRange(NSRange(location: 3, length: 4))
  precondition(RichDocument.runs(in: editor.textStorage!).count == 1, "Paste added a mark")
  let undo = editor.undoManager!
  // Isolate the formatting command from the setup edits in this same event.
  undo.removeAllActions()
  undo.groupsByEvent = false
  undo.beginUndoGrouping()
  editor.applyStyle(WritingAction.colors[2])
  undo.endUndoGrouping()
  precondition(RichDocument.runs(in: editor.textStorage!).count == 2)
  precondition(undo.canUndo, "Missing rich undo")
  undo.undo()
  precondition(RichDocument.runs(in: editor.textStorage!).count == 1 && logical() == "🌱 bold",
    "Undo restored \(editor.string.debugDescription), \(RichDocument.runs(in: editor.textStorage!))")
  precondition(undo.canRedo)
  undo.redo()
  precondition(RichDocument.runs(in: editor.textStorage!).count == 2 && logical() == "🌱 bold")
  native.contentView = nil
  native.orderOut(nil)
  for (input, visible, kind) in [
    ("[[Roadmap|Plan]]", "Plan", "wiki"), ("![Chart](chart.png)", "\u{fffc}", "image"),
    ("<https://example.org>", "https://example.org", "url"), ("$x+1$", "\u{fffc}", "math"),
    ("See [^1]", "See 1", "footnote"),
    ("```swift\n**literal**\n```\n", "**literal**\n\n", "fence"),
    ("H~2~O", "H2O", "html"), ("x^2^", "x2", "html"), ("<mark>test</mark>", "test", "highlight"),
    ("Title\n===\n", "Title\n", "heading"), ("---\n", "────────────\n", "rule"),
    ("| A | B |\n| --- | --- |\n| C | D |\n", "A\tB\nC\tD\n", "tableRow")
  ] {
    editor.loadRich("", runs: [], embeds: [])
    for c in input { editor.insertText(String(c), replacementRange: editor.selectedRange()) }
    let runs = RichDocument.runs(in: editor.textStorage!)
    if kind == "tableRow" {
      // Complete typed Markdown tables collapse into one native table attachment.
      precondition(logical() == "\u{fffc}\n", "Typed \(input.debugDescription) produced \(logical().debugDescription)")
      guard let payload = runs.first(where: { $0.kind == "payload" }),
        let table = HaruTableBlock.fromPayload(payload.value)
      else { preconditionFailure("Typed table did not produce a table payload: \(runs)") }
      precondition(table.columnCount == 2 && table.totalRowCount == 2)
    } else {
      precondition(logical() == visible, "Typed \(input.debugDescription) produced \(logical().debugDescription)")
      precondition(runs.contains(where: { $0.kind == kind }), "Missing \(kind) in \(runs)")
    }
    for i in 0...editor.textStorage!.length {
      editor.setSelectedRange(NSRange(location: i, length: 0))
      editor.updateMarkers(focused: true)
    }
    if kind == "tableRow" {
      precondition(logical() == "\u{fffc}\n" && RichDocument.runs(in: editor.textStorage!) == runs)
    } else {
      precondition(logical() == visible && RichDocument.runs(in: editor.textStorage!) == runs)
    }
  }
  editor.loadRich("", runs: [], embeds: [])
  precondition(editor.performEdit("template", label: "**Ready**"))
  precondition(logical() == "Ready")
  precondition(editor.performEdit("footnote"))
  precondition(logical() == "Ready1\n\n1 ", logical())
  precondition(RichDocument.runs(in: editor.textStorage!).filter { $0.kind == "footnote" }.count == 2)
  editor.loadRich("", runs: [], embeds: [])
  precondition(editor.performEdit("formula"))
  precondition(logical() == "\u{fffc}" && RichDocument.runs(in: editor.textStorage!).contains { $0.kind == "payload" })
  editor.loadRich("", runs: [], embeds: [])
  editor.applyStyle(.table)
  editor.setSelectedRange(NSRange(location: 0, length: 0))
  precondition(editor.performEdit("column"))
  editor.setSelectedRange(NSRange(location: 0, length: 0))
  precondition(editor.performEdit("row"))
  guard let payloadRun = RichDocument.runs(in: editor.textStorage!).first(where: { $0.kind == "payload" }),
    let resizedTable = HaruTableBlock.fromPayload(payloadRun.value)
  else { preconditionFailure("Native table actions lost the table payload") }
  precondition(resizedTable.columnCount == 4 && resizedTable.totalRowCount == 4)
  let tile = NSImage(size: NSSize(width: 80, height: 40), flipped: false) { rect in
    NSColor.systemGreen.setFill()
    rect.fill()
    return true
  }
  let imageData = tile.tiffRepresentation!
  editor.inlineFile = { $0 == "haru-file:chart" ? imageData : nil }
  editor.loadRich(#"<div><b>Chart</b><img src="haru-file:chart" alt="Plot"></div>"#, runs: nil, embeds: [])
  precondition(logical() == "Chart\u{fffc}", logical())
  let picture = editor.textStorage!.attribute(.attachment, at: 5, effectiveRange: nil) as? NSTextAttachment
  precondition(picture?.image != nil && picture!.bounds.width == picture!.bounds.height*2, "Image not decoded")
  editor.loadRich(#"$$\frac{\sqrt{x_1^2}}{\alpha}$$"#, runs: nil, embeds: [])
  precondition(logical() == "\u{fffc}")
  let equation = editor.textStorage!.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment
  precondition(equation?.image?.tiffRepresentation != nil && equation!.bounds.height > 32, "Missing fraction")
  let savedRuns = RichDocument.runs(in: editor.textStorage!)
  editor.loadRich("", runs: [], embeds: [])
  editor.loadRich("\u{fffc}", runs: savedRuns, embeds: [])
  precondition(RichDocument.runs(in: editor.textStorage!) == savedRuns)
  let triangle = #"""
  \newcommand{\vertex}[4]{\fill[blue] (#1,#2) circle (2pt) node[#3] {$#4$};}
  \begin{tikzpicture}
    \draw[gray!30,step=0.5] (0,0) grid (6,3);
    \draw[blue,very thick,->] (0,0) -- node[above left] {$\vec{v}$} (4,3);
    \draw[orange,thick,dashed] (4,3) -- (4,0) -- (0,0);
    \vertex{0}{0}{below}{O}
    \vertex{4}{3}{above}{P=(4,3)}
    \vertex{4}{0}{below}{x=4}
  \end{tikzpicture}
  """#
  let macro = #"\newcommand{\half}[1]{\frac{#1}{2}} $\half{x}$"#
  precondition(haruFormulaMathml(source: macro) == haruFormulaMathml(source: #"\frac{x}{2}"#))
  let graph = #"\tikz{\node[draw,circle] (A) at (0,0) {A}; \node[draw] (B) at (4,2) {B}; \draw[->] (A) -- (B);}"#
  let ticks = #"\begin{tikzpicture}\foreach \x in {0,...,4} {\draw (\x,0) -- (\x,3);} \draw (1,1) ellipse (1 and 0.5); \draw (3,0) arc (0:180:1);\end{tikzpicture}"#
  let bare = #"\draw (0,0) .. controls (1,0) and (2,3) .. (5,3);"#
  precondition(TikZ.render(#"\draw (0,0) grid (9999,9999);"#,size:16) == nil)
  precondition(TikZ.render(#"\draw (0,0) -- (nan,1);"#,size:16) == nil)
  for source in [triangle, macro, graph, ticks, bare, #"\begin{pmatrix}1&2\\3&4\end{pmatrix}"#, #"\[\sqrt[3]{x}\]"#,
                 #"\(\hat{a}+\vec{v}\)"#, #"\mathbb{R}"#, #"$\custom{x}+2$"#,
                 #"\frac{unfinished}"#, #"x = \binom{n}{k}"#] {
    editor.loadRich("", runs: [], embeds: [])
    let item = NSPasteboardItem()
    item.setString(source, forType: .string)
    editor.pasteText(source, from: item)
    precondition(logical() == "\u{fffc}", "TeX paste remained literal: \(source) => \(logical())")
    let media = editor.textStorage!.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment
    precondition(media?.image?.tiffRepresentation != nil, "No preview for \(source)")
    let payload = RichDocument.runs(in: editor.textStorage!).first { $0.kind == "payload" }!
    let contents = try JSONDecoder().decode(String.self, from: Data(payload.value.utf8))
    if [triangle,graph,ticks,bare].contains(source) {
      precondition(contents == source && media!.image!.size.height > 110 && media!.image!.size.width > 175, "Diagram fallback")
    }
    precondition(source.contains(contents) && !contents.isEmpty)
  }
  let computed = #"""
  \usetikzlibrary{calc,positioning,arrows.meta}
  \begin{tikzpicture}[box/.style={draw=blue,rounded corners,fill=blue!10,minimum width=18mm,minimum height=8mm}]
    \node[box] (a) {Start};
    \node[box,right=3cm of a] (b) {End};
    \node[box,above=1cm] (m) at ($(a)!0.5!(b)$) {$x^2$};
    \draw[-{Stealth},thick] (a) -- (m) -- (b);
    \draw[red,dashed] (a) to[bend right] (b);
  \end{tikzpicture}
  """#
  for source in [computed, #"\begin{axis}\addplot {x^2};\end{axis}"#,
                 #"\begin{tikzcd} A \arrow[r] & B \end{tikzcd}"#] {
    precondition(TikZ.recognizes(source))
    precondition(haruExpandTex(source: source).flatMap { TikZ.render($0, size: 16) } == nil)
    editor.loadRich("", runs: [], embeds: [])
    let item = NSPasteboardItem()
    item.setString(source, forType: .string)
    editor.pasteText(source, from: item)
    precondition(logical() == "\u{fffc}")
    let runs = RichDocument.runs(in: editor.textStorage!)
    let raw = runs.first { $0.kind == "payload" }!.value
    let decoded = try JSONDecoder().decode(String.self, from: Data(raw.utf8))
    precondition(decoded == source)
    editor.loadRich("\u{fffc}", runs: runs, embeds: [])
    let object = editor.textStorage!.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment
    precondition(object?.image?.tiffRepresentation != nil)
    precondition(RichDocument.runs(in: editor.textStorage!) == runs)
  }
  print("PASS unsupported diagrams retain their original source across paste and reload")
  try await checkOfflineObjects(editor, native)
  precondition(RichDocument.pasted("See C:\\temp\\file").body == "See C:\\temp\\file")
  print("PASS TeX paste, matrices, accents, indexed roots, custom macros and incomplete expressions")
  let original = "🌱 ![Photo](haru-file:chart) $x^2$ \u{fffc}"
  let shifted = RichDocument(body: original, runs: nil, embeds: [DocumentEmbed(offset: original.utf16.count-1, id: "photo")])
  precondition(shifted.embeds.first?.offset == shifted.body.utf16.count-1)
  if ProcessInfo.processInfo.environment["HARU_RENDER"] == "1" {
    editor.frame = NSRect(x: 0, y: 0, width: 530, height: 190)
    editor.textContainer?.widthTracksTextView = true
    editor.drawsBackground = false
    editor.appearance = NSAppearance(named: .aqua)
    native.contentView = editor
    native.setContentSize(editor.frame.size)
    editor.loadRich("**Image**   ![Chart](haru-file:chart)\n\n**Equation**   $$\\frac{\\sqrt{x_1^2+1}}{\\alpha} = y^2$$\n\n<div>Formatted <strong>HTML</strong> &amp; <em>text</em></div>", runs: nil, embeds: [])
    editor.setSelectedRange(NSRange(location: 0, length: 0))
    editor.layoutSubtreeIfNeeded()
    if let rep = editor.bitmapImageRepForCachingDisplay(in: editor.bounds) {
      editor.cacheDisplay(in: editor.bounds, to: rep)
      try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "build/workflow-inline-objects.png"))
    }
    native.setContentSize(NSSize(width: 640, height: 380))
    editor.loadRich(#"""
    $$A=\begin{pmatrix}a&b\\c&d\end{pmatrix} \qquad f(x)=\begin{cases}x^2&x\geq 0\\-x&\text{otherwise}\end{cases}$$

    $$\sum\limits_{k=1}^{n} k=\frac{n(n+1)}{2} \quad \binom{n}{k} \quad \sqrt[3]{x+1}$$

    $$\vec{v}\in\mathbb{R}^3 \qquad \hat{x}=\frac{\alpha}{\beta} \quad \boxed{x^2+1}$$

    $$\myOperator{x} + \gamma$$
    """#, runs: nil, embeds: [])
    editor.setSelectedRange(NSRange(location: 0, length: 0))
    editor.layoutSubtreeIfNeeded()
    if let rep = editor.bitmapImageRepForCachingDisplay(in: editor.bounds) {
      editor.cacheDisplay(in: editor.bounds, to: rep)
      try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "build/workflow-latex.png"))
    }
    native.setContentSize(NSSize(width: 360, height: 260))
    editor.loadRich(triangle, runs: nil, embeds: [])
    editor.setSelectedRange(NSRange(location: 0, length: 0))
    editor.layoutSubtreeIfNeeded()
    if let rep = editor.bitmapImageRepForCachingDisplay(in: editor.bounds) {
      editor.cacheDisplay(in: editor.bounds, to: rep)
      try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "build/workflow-tikz.png"))
    }
    native.contentView = nil
  }
  print("PASS native image, typeset fraction, HTML projection, reload and attachment offsets")
  print("PASS rich import, repeated selections, formatting, checklist, typing, clipboard, undo and redo")
  let phrase = "Ready 🌱 한국어"
  var source = phrase
  var selection = NSRange(location: 0, length: source.utf16.count)
  for action in WritingAction.colors {
    let edit = action.highlightEdit(source, selection: selection)!
    source = edit.body
    selection = edit.selection
    precondition((source as NSString).substring(with: selection) == phrase)
    let value = NSMutableAttributedString(string: source)
    Formatting.render(value, base: base, range: NSRange(location: 0, length: value.length))
    let background = value.attribute(.backgroundColor, at: selection.location, effectiveRange: nil) as? NSColor
    if let shade = HighlightShade(rawValue: action.marker) {
      precondition(background == shade.color.withAlphaComponent(0.34))
    } else { precondition(background == nil && source == phrase) }
  }
  precondition(WritingAction.colors[1].highlightEdit("`code`", selection: NSRange(location: 1, length: 4)) == nil)
  print("PASS highlight colors, recoloring, removal and code protection")
  let media = HaruEmbedAttachment(embedID: "photo", mediaKey: "first", kindRaw: "image")
  view.string = "First\nSecond\n"
  view.setSelectedRange(NSRange(location: 13, length: 0))
  view.insertEmbed(media)
  view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
  precondition(view.selectedRange() == NSRange(location: 13, length: 1))
  view.moveBlock(media, to: 6)
  precondition(view.string == "First\n\u{fffc}\nSecond\n")
  view.moveBlock(media, to: view.string.utf16.count)
  precondition(view.string == "First\nSecond\n\u{fffc}\n")
  view.makeAttachment = { HaruEmbedAttachment(embedID: $0, mediaKey: "cropped", kindRaw: "image") }
  view.loadProjection(view.string, embeds: [(13, "photo")])
  let changed = view.textStorage!.attribute(.attachment, at: 13, effectiveRange: nil) as! HaruEmbedAttachment
  precondition(changed.mediaKey == "cropped")
  changed.displayFraction = 0.5
  precondition(changed.mediaWidth(600) == 300 && changed.mediaWidth(90) == 90)
  print("PASS checklist rendering, selection, move, resize and replacement")
  guard let path = ProcessInfo.processInfo.environment["HARU_EDITOR_FIXTURES"] else { return }
  let directory = URL(fileURLWithPath: path)
  struct Example: Decodable { let markdown: String; let example: Int }
  let examples = try JSONDecoder().decode([Example].self, from: Data(contentsOf: directory.appendingPathComponent("spec.json")))
  precondition(examples.count == 652)
  for example in examples {
    let value = NSMutableAttributedString(string: example.markdown)
    let range = NSRange(location: 0, length: value.length)
    Formatting.render(value, base: base, range: range)
    let once = value.copy() as! NSAttributedString
    Formatting.render(value, base: base, range: range)
    precondition(value.string == example.markdown && once.isEqual(to: value), "CommonMark \(example.example)")
    for span in Writing.spans(value.string) {
      precondition(span.start >= 0 && span.start + span.length <= value.length, "Invalid offset \(example.example)")
    }
  }
  print("PASS 652 CommonMark source preservation, render stability and UTF-16 range checks")
  let audio = try AVAudioPlayer(contentsOf: directory.appendingPathComponent("tone.wav"))
  audio.volume = 0
  precondition(audio.duration > 4 && audio.play())
  audio.currentTime = 2
  audio.pause()
  precondition(audio.currentTime >= 1.9)
  let asset = AVURLAsset(url: directory.appendingPathComponent("bars.mp4"))
  let playable = try await asset.load(.isPlayable)
  let frame = try await AVAssetImageGenerator(asset: asset).image(at: CMTime(seconds: 1, preferredTimescale: 600))
  precondition(playable && frame.image.width == 320)
  let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
  player.isMuted = true
  player.play()
  for _ in 0..<100 {
    if player.currentTime().seconds > 0.05 { break }
    try await Task.sleep(for: .milliseconds(50))
  }
  player.pause()
  precondition(player.currentTime().seconds > 0.05)
  await player.seek(to: CMTime(seconds: 3, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
  precondition(abs(player.currentTime().seconds - 3) < 0.1)
  let crop = ImageTransform.crop(frame.image, normalized: CGRect(x: 0.25, y: 0, width: 0.5, height: 1))
  precondition(crop?.1 == 160 && crop?.2 == 180)
  print("PASS audio playback and seek, video playback, seek, decoding and pixel crop")
}
