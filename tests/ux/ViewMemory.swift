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
      w.setSort("date")
      let stored: TaskList.ListPresentation? = w.views.read("scope.Today")
      precondition(stored?.layout == "Timeline")
      w.browse(group: "parent")
      w.layout = .board
      w.boardGrouping = "Priority"
      w.listProperties = [.due, .labels, .estimate]
      w.boardProperties = [.status, .planned, .subtasks]
      w.includeSublists = false
      w.showCompletedInList = true
      w.setSort("priority")
      w.setGrouping("Section")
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
      precondition(fresh.layout == .board && fresh.boardProperties == [.status, .planned, .subtasks] && fresh.boardGrouping == "Priority")
      precondition(fresh.listProperties == [.due, .labels, .estimate])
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
      fresh.boardProperties = [.planned]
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
      precondition(fresh.layout == .board && fresh.filter.starred && fresh.boardProperties == [.planned])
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
