import AppKit

@main struct ViewMemory {
  @MainActor static func main() async throws {
    precondition(ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-views.") == true)
    _ = NSApplication.shared
    let w = AppModel()
    precondition(w.ready, w.error ?? "Library unavailable")
    #if TASKS
      // A temporarily unavailable layout must survive a fallback and other edits.
      w.views.write(TaskList.ListPresentation(layout: "Timeline"), to: "scope.Today")
      w.browse(.today)
      precondition(w.layout == .list)
      precondition(!TaskDisplayConfiguration(w).layouts.contains(.timeline))
      w.applyDisplay(.layout(.timeline))
      precondition(w.layout == .list)
      w.applyDisplay(.sort("date"))
      let stored: TaskList.ListPresentation? = w.views.read("scope.Today")
      precondition(stored?.layout == "Timeline")
      w.browse(group: "parent")
      w.applyDisplay(.layout(.board))
      w.applyDisplay(.columns("Priority"))
      let before = w.boardProperties
      w.applyDisplay(.property(.board, .date, !before.contains(.date)))
      precondition(w.boardProperties.symmetricDifference(before) == [.date])
      w.listProperties = [.date, .labels, .estimate]
      w.boardProperties = [.date, .subtasks]
      w.includeSublists = false
      w.showCompletedInList = true
      w.setSort("priority")
      w.setGrouping("Section")
      precondition(w.viewModified)
      w.saveDefaultView()
      precondition(!w.viewModified)
      w.filter.text = "temporary"
      w.browse(.upcoming)
      precondition(w.layout == .list && w.filter.text.isEmpty && w.filter.sort == nil)
      w.layout = .timeline
      w.timelineScale = 24.8
      w.timelineGroup = "Status"
      w.browse(.today)
      w.layout = .matrix
      w.browse(.trash)
      precondition(w.layout == .list)
      w.browse(.upcoming)
      precondition(w.layout == .timeline && w.timelineScale == 24.8)
      precondition(w.timelineGroup == "Status")
      w.browse(.today)
      precondition(w.layout == .matrix)
      w.browse(group: "child")
      precondition(w.layout == .list && w.includeSublists && !w.showCompletedInList)
      w.layout = .graph
      w.useViewAsDefault()
      let fresh = TaskList()
      fresh.browse(group: "parent")
      precondition(fresh.layout == .board && fresh.boardProperties == [.date, .subtasks] && fresh.boardGrouping == "Priority")
      precondition(fresh.listProperties == [.date, .labels, .estimate])
      precondition(!fresh.includeSublists && fresh.showCompletedInList)
      precondition(fresh.filter.sort == "priority" && fresh.filter.grouping == "Section")
      precondition(fresh.filter.text.isEmpty)
      fresh.resetView()
      precondition(fresh.layout == .graph && fresh.filter.sort == nil)
      fresh.openNamedView("search.a", criteria: SearchFilter(tag: "a"))
      fresh.layout = .board
      fresh.openNamedView("tag.a", criteria: SearchFilter(tag: "a"))
      precondition(fresh.layout == .list)
      fresh.openNamedView("search.a", criteria: SearchFilter(tag: "a"))
      precondition(fresh.layout == .board)
      fresh.browse(.inbox)
      fresh.filter.starred = true
      fresh.layout = .board
      fresh.boardProperties = [.date]
      precondition(fresh.saveView(named: "Pinned"), fresh.error ?? "Save view failed")
      let pinned = fresh.savedViews[0]
      precondition(!fresh.viewModified)
      fresh.layout = .list
      fresh.clearFilterCriteria()
      precondition(fresh.viewModified)
      fresh.browse(.today)
      precondition(fresh.savedViews.isEmpty && fresh.selectedViewID == nil)
      fresh.browse(.inbox)
      precondition(fresh.selectedViewID == pinned.id && fresh.viewModified && !fresh.filter.starred)
      fresh.selectView(pinned)
      precondition(fresh.viewModified && !fresh.filter.starred)
      fresh.createTemporaryView()
      let temporary = fresh.activeView
      precondition(!fresh.hasActiveFilter)
      fresh.layout = .matrix
      fresh.selectView(pinned)
      precondition(fresh.viewModified && fresh.layout == .list)
      fresh.activateView(temporary)
      precondition(fresh.layout == .matrix)
      fresh.discardTemporaryView()
      fresh.selectView(pinned)
      fresh.revertView()
      precondition(fresh.layout == .board && fresh.filter.starred && fresh.boardProperties == [.date])
      fresh.setSort("priority")
      precondition(fresh.saveView(named: pinned.name, updating: pinned))
      precondition(!fresh.viewModified)
      let reopened = TaskList()
      reopened.browse(.inbox)
      precondition(reopened.selectedViewID == nil && !reopened.hasActiveFilter && reopened.filter.sort == nil)
      reopened.openSavedView(reopened.savedViews[0])
      precondition(reopened.filter.sort == "priority" && reopened.filter.starred)
      reopened.duplicateView(reopened.savedViews[0])
      precondition(reopened.savedViews.count == 2)
      let copyID = reopened.savedViews[1].id
      precondition(reopened.moveView(copyID, to: pinned.id))
      precondition(reopened.savedViews.first?.id == copyID)
      precondition(reopened.renameView(reopened.savedViews[0], to: "Another view"))
      precondition(reopened.savedViews[0].name == "Another view")
      precondition(reopened.deleteView(reopened.savedViews[1]))
      precondition(reopened.selectedViewID == nil && !reopened.hasActiveFilter)
      precondition(reopened.deleteView(reopened.savedViews[0]) && reopened.savedViews.isEmpty)
      let legacy = CollectionRecord(kind: .search, filter: SearchFilter(text: "older"), name: "Old filter")
      precondition(reopened.saveGroup(legacy))
      precondition(reopened.savedViews.isEmpty)
      reopened.openSavedView(legacy)
      precondition(reopened.scope == .all && reopened.filter.text == "older")
      precondition(reopened.deleteView(reopened.savedViews[0]))

      let high = TaskRule(field: "priority", value: "high")
      let medium = TaskRule(field: "priority", value: "medium")
      let status = TaskRule(field: "status", value: "active")
      let priorities = TaskRule(op: "any", children: [high, medium])
      let all = TaskRule(op: "all", children: [priorities, status])
      let reordered = TaskRule(op: "all", children: [
        TaskRule(field: "status", value: "active"), TaskRule(op: "any", children: [medium, high, high])])
      precondition(all.semanticallyEquals(reordered))
      precondition(!all.semanticallyEquals(TaskRule(op: "any", children: [priorities, status])))
      precondition(SearchFilter(tag: "a").semanticallyMatchesCriteria(
        SearchFilter(rule: TaskRule(field: "tag", value: "a"))))
      precondition(TaskPropertyKey.migrated(["planned", "due"]) == [.date])
      precondition(TaskViewPresentation().comparable ==
        TaskViewPresentation(boardGrouping: "Status", boardLanes: "None").comparable)
      precondition(TaskViewPresentation().comparable != TaskViewPresentation(listProperties: []).comparable)

      let local = TaskList()
      local.browse(.today)
      local.createTemporaryView()
      local.layout = .board
      local.listProperties = TaskPropertyKey.migrated(["status", "priority"])
      precondition(local.listProperties == [.priority])
      local.filter.rule = all
      precondition(local.filterConditions.count == 2)
      let preference: TaskViewPresentation? = local.views.read(local.viewKey)
      precondition(preference?.layout == "Timeline")
      precondition(!local.saveView(named: " ") && local.temporaryViews.count == 1)
      precondition(local.saveView(named: "Review") && local.temporaryViews.isEmpty)
      local.filter.rule = reordered
      precondition(!local.viewModified)
      local.clearFilterCriteria()
      precondition(local.scope == .today && local.viewModified)
      local.revertView()
      precondition(!local.viewModified && local.filterConditions.count == 2)

      let remote = TaskList()
      remote.browse(.today)
      remote.selectView(remote.savedViews.first)
      remote.layout = .matrix
      precondition(remote.saveView(named: "Review", updating: remote.selectedView))
      local.reload()
      precondition(local.layout == .matrix && !local.viewModified)
      local.layout = .board
      remote.layout = .list
      precondition(remote.saveView(named: "Review", updating: remote.selectedView))
      precondition(!local.saveView(named: "Review", updating: local.selectedView))
      local.reload()
      precondition(local.viewConflict && local.viewModified && local.layout == .board)
      precondition(!local.saveView(named: "Review", updating: local.selectedView))
      precondition(remote.deleteView(remote.savedViews[0]))
      local.reload()
      precondition(local.selectedViewID == nil && local.temporaryViews.contains(local.activeView))
      precondition(local.layout == .board)
      local.discardTemporaryView()
      precondition(local.layout == .list && !local.hasActiveFilter)

      let tabs = TaskList()
      let ordinary = CollectionRecord(kind: .project, name: "List")
      var project = CollectionRecord(kind: .project, name: "Project")
      project.planning = ProjectPlan(status: "Active")
      precondition(tabs.saveGroup(ordinary) && tabs.saveGroup(project))
      for scope in [Scope.inbox, .today, .upcoming, .all] {
        tabs.browse(scope)
        precondition(tabs.canUseViews && !tabs.hasProjectOverview)
      }
      tabs.browse(group: ordinary.id)
      tabs.openProjectOverview()
      precondition(tabs.canUseViews && !tabs.showingOverview)
      tabs.browse(group: project.id)
      precondition(tabs.hasProjectOverview && !tabs.showingOverview)
      tabs.layout = .board
      tabs.openProjectOverview()
      precondition(tabs.layout == .overview && tabs.paneLayout == .overview)
      tabs.layout = .matrix
      tabs.applySavedFilter(SearchFilter(text: "ignored"))
      precondition(tabs.showingOverview && !tabs.canSaveView && !tabs.saveView(named: "Ignored"))
      tabs.activateView(.defaultView)
      precondition(tabs.layout == .board && !tabs.hasActiveFilter && tabs.viewModified)
      precondition(tabs.saveView(named: "High priority"))
      let savedTab = tabs.activeView
      tabs.filter.starred = true
      tabs.layout = .matrix
      await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
      }
      tabs.layout = .overview
      tabs.travel(back: true, in: tabs.visible)
      precondition(tabs.activeView == savedTab && tabs.filter.starred && tabs.layout == .matrix)
      tabs.travel(back: false, in: tabs.visible)
      precondition(tabs.showingOverview)
      let restoredPane = TaskList()
      restoredPane.restorePane(tabs.paneRestoration)
      precondition(restoredPane.showingOverview)
      tabs.createTemporaryView()
      let draft = tabs.activeView
      tabs.filter.text = "draft"
      tabs.openProjectOverview()
      tabs.activateView(savedTab)
      precondition(tabs.filter.starred && tabs.layout == .matrix && tabs.viewModified)
      tabs.openProjectOverview()
      tabs.activateView(draft)
      precondition(tabs.filter.text == "draft" && !tabs.showingOverview)

      var old = CollectionRecord(kind: .search, filter: SearchFilter(), name: "Legacy overview")
      old.viewScope = tabs.viewKey
      old.viewPresentation = TaskViewPresentation(layout: TaskLayout.overview.rawValue)
      precondition(tabs.saveGroup(old))
      tabs.openSavedView(old)
      precondition(tabs.layout == .list && tabs.selectedViewID == old.id)
      restoredPane.reload()
      var oldPane = tabs.paneRestoration
      restoredPane.restorePane(oldPane)
      precondition(!restoredPane.showingOverview && restoredPane.selectedViewID == old.id)
      oldPane.projectOverview = nil
      restoredPane.restorePane(oldPane)
      precondition(restoredPane.showingOverview)
      tabs.openProjectOverview()
      tabs.activateView(.saved(old.id))
      precondition(tabs.selectedView?.viewPresentation?.layout == TaskLayout.overview.rawValue)
    #elseif NOTES
      w.browse(group: "research")
      w.sort = "title"
      w.gallery = true
      let note = UUID()
      w.toggleBoard(note)
      w.browse(group: "other")
      precondition(!w.gallery)
      w.sort = "oldest"
      w.useViewAsDefault()
      let fresh = Notebook()
      fresh.browse(group: "research")
      precondition(fresh.gallery && fresh.sort == "title")
      precondition(fresh.showsBoard(note) && !fresh.showsBoard(UUID()))
      fresh.resetView()
      precondition(!fresh.gallery && fresh.sort == "oldest")
      fresh.openNamedView("tag.a", criteria: SearchFilter(tag: "a"))
      fresh.gallery = true
      fresh.openNamedView("search.a", criteria: SearchFilter(tag: "a"))
      precondition(!fresh.gallery)
      var pinned = Note(title: "Pinned", body: "")
      pinned.pinned = true
      pinned.collectionID = "research"
      fresh.items = [pinned, Note(title: "Other", body: "")]
      fresh.browse(group: "research")
      precondition(fresh.visible.map(\.id) == [pinned.id])
      fresh.browse(criteria: SearchFilter(starred: true))
      precondition(fresh.visible.map(\.id) == [pinned.id])
      fresh.items[0].trashed = true
      precondition(fresh.visible.isEmpty && fresh.totalTrashEntriesCount == 1)
      fresh.browse(group: "research")
      precondition(fresh.visible.isEmpty)
      fresh.items[0].trashed = false
      precondition(fresh.visible.count == 1 && fresh.totalTrashEntriesCount == 0)
    #elseif JOURNAL
      w.selectJournal("travel")
      w.chooseMode(.maps)
      w.selectJournal("daily")
      precondition(w.viewMode == .timeline)
      w.chooseMode(.calendar)
      w.useViewAsDefault()
      w.browse(.trash)
      precondition(w.viewMode == .timeline)
      let fresh = Diary()
      fresh.selectJournal("travel")
      precondition(fresh.viewMode == .maps)
      fresh.viewMode = .timeline
      fresh.selectJournal("daily")
      precondition(fresh.viewMode == .calendar)
      fresh.selectJournal("travel")
      precondition(fresh.viewMode == .maps)
      fresh.resetView()
      precondition(fresh.viewMode == .calendar)
    #endif
    // Travel must restore a visit without turning it into a preference edit.
    let history = AppModel()
    history.openNamedView("search.one", criteria: SearchFilter(tag: "one"))
    history.listOffset = 143
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
    history.openNamedView("search.two", criteria: SearchFilter(tag: "two"))
    history.travel(back: true, in: history.visible)
    precondition(history.namedView == "search.one" && history.filter.tag == "one")
    precondition(history.restoredOffset == 143)
    history.travel(back: false, in: history.visible)
    precondition(history.namedView == "search.two" && history.filter.tag == "two")

    history.listOffset = 82
    let saved = history.scenePlaces(history.viewKey)
    let restored = AppModel()
    restored.resumePlaces(saved, key: restored.viewKey, rows: restored.visible)
    restored.openNamedView("search.two", criteria: SearchFilter(tag: "two"))
    precondition(restored.restoredOffset == 82)
    print("PASS \(w.kind.rawValue) view memory")
  }
}
