import AppKit
import SwiftUI

#if HARU_EVENT_MODULE
  @testable import HaruBench
#endif

@MainActor enum ScaleBench {
  static let env = ProcessInfo.processInfo.environment
  static let groups = max(4, Int(env["HARU_GROUPS"] ?? "") ?? 16)
  #if TASKS
    static let kind = GroupKind.project
    typealias Row = Todo
  #elseif NOTES
    static let kind = GroupKind.folder
    typealias Row = Note
  #else
    static let kind = GroupKind.journal
    typealias Row = Entry
  #endif

  static func seed(syncWorkload: Bool = false) throws {
    var folders = [CollectionRecord]()
    var tags = [CollectionRecord]()
    for i in 0..<groups {
      let parent = i % 4 == 0 || kind == .journal ? nil : folders[i - 1].id
      folders.append(CollectionRecord(kind: kind, name: "Group \(i)", parentID: parent))
      tags.append(CollectionRecord(kind: .tag, name: "Tag \(i)"))
    }
    var catalog = folders + tags
    catalog.append(
      CollectionRecord(kind: .search, filter: SearchFilter(tag: tags[0].id), name: "Saved"))
    #if TASKS
      let goal = HabitGoal(
        from: HabitGoal.dayKey(Date()), schedule: .weekly, target: 150, unit: .minutes)
      catalog.append(
        CollectionRecord(habit: HabitDefinition(goals: [goal]), kind: .habit, name: "Exercise"))
    #endif
    let now = Date()
    let items = (0..<UXWorkload.count).map { i -> Row in
      let body: String
      if !syncWorkload, i < 24, env["HARU_EDITOR_SCROLL"] == "1" {
        let paragraph = "Section \(i) · **Important** details, `inline code`, 한글, café and 🌱. Read this paragraph before the next step.\n"
        body = String(repeating: paragraph, count: 480)
      } else if syncWorkload {
        let paragraph = "Review the handoff for team \(i % groups). Follow up with design about the next milestone. 회의 메모 · café \(i)\n"
        #if TASKS
        body = i % 3 == 0 ? "" : String(repeating: paragraph, count: i % 19 == 0 ? 12 : 1)
        #else
        body = String(repeating: paragraph, count: i % 101 == 0 ? 100 : 1 + i % 9)
        #endif
      } else {
        body = String(repeating: "Haru 한글 café \(i)\n", count: i < 24 ? 150 : 2)
      }
      #if TASKS
        var row = Todo(title: "Task \(i)", body: body)
        switch i % 13 {
        case 1: row.taskDate = TaskDate(now)
        case 2: row.taskDate = TaskDate(now.addingTimeInterval(86400 * 3))
        case 3: row.completed = now
        case 4: row.canceled = now
        default: break
        }
      #elseif NOTES
        var row = Note(title: "Note \(i)", body: body)
        row.pinned = i % 17 == 0
      #else
        var row = Entry(date: now.addingTimeInterval(-Double(i) * 3600), body: body)
      #endif
      if syncWorkload {
        row.modified = now.addingTimeInterval(-Double(i) * 3600)
        #if TASKS
        row.priority = i % 4
        row.estimate = 15 * (1 + i % 8)
        row.section = "Milestone \(i % 5)"
        #endif
      }
      row.trashed = i % 29 == 28
      if i % 7 != 6 { row.collectionID = folders[i % groups].id }
      row.tagIDs = [tags[i % groups].id]
      return row
    }
    // Nested project validation scans the store. Validate the hierarchy before adding items.
    for archive in [
      LibraryArchive<Row>(domain: Row.domain, format: 1, groups: catalog, items: []),
      LibraryArchive(domain: Row.domain, format: 1, groups: [], items: items),
    ] {
      let data = try JSONEncoder().encode(archive)
      let request = try Storage.Request(
        Row.domain, .importArchive(data: String(decoding: data, as: UTF8.self)))
      _ = try Storage.perform(request, as: Row.self)
    }
  }

  static func exercise(
    _ w: AppModel, _ window: NSWindow,
    _ measure: (String, Int, (Int) -> Void) -> Void
  ) {
    let folders = w.catalog.groups(kind)
    let tag = w.catalog.groups(.tag).first!
    let saved = w.catalog.groups(.search).first!
    precondition(folders.count >= groups)
    let root = folders.first { $0.name == "Group 0" }!
    let records = Array(w.visible.prefix(12))
    precondition(records.count == 12)
    let rounds = max(1, Int(env["HARU_ROUNDS"] ?? "") ?? 2)
    let phase = env["HARU_PHASE"] ?? "all"
    func run(_ key: String) -> Bool { phase == "all" || phase == key }
    func all() {
      #if JOURNAL
        w.selectJournal(nil)
      #else
        w.browse(.all)
      #endif
    }
    func group() {
      #if JOURNAL
        w.selectJournal(root.id)
      #else
        w.browse(group: root.id)
      #endif
    }
    func descendants(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(descendants) }
    func scroll(_ name: String, _ low: CGFloat, _ high: CGFloat) {
      let candidates = descendants(window.contentView!).compactMap { $0 as? NSScrollView }.filter {
        let x = $0.convert($0.bounds, to: nil).midX
        return x >= low && x < high && !$0.isHiddenOrHasHiddenAncestor && $0.visibleRect.height > 50
          && ($0.documentView?.frame.height ?? 0) > $0.contentSize.height + 10
      }
      guard let list = candidates.max(by: { $0.frame.width < $1.frame.width }),
        let doc = list.documentView
      else {
        print("skip", name)
        return
      }
      print("scroll frame", name, list.convert(list.bounds, to: nil), doc.frame.height)
      measure(name, 8) { i in
        let y = min(
          doc.frame.height - list.contentSize.height, CGFloat(i < 4 ? i + 1 : 7 - i) * 128)
        list.contentView.scroll(to: NSPoint(x: 0, y: y))
        list.reflectScrolledClipView(list.contentView)
      }
    }
    if run("nav") {
      scroll("sidebar scroll", 0, 235)
      scroll("list scroll", 235, 1600)
      for _ in 0..<rounds {
        #if TASKS
          for i in 0..<3 {
            let id = folders.first { $0.name == "Group \(i)" }!.id
            measure("tree depth \(i+1)", 1) { _ in w.toggleListExpanded(id) }
          }
          measure("tree reset", 1) { _ in w.expandedLists = [] }
        #endif
        measure("group", 1) { _ in group() }
        print("group rows", w.visible.count)
        precondition(!w.visible.isEmpty)
        measure("tag", 1) { _ in
          w.openNamedView("tag." + tag.id, criteria: SearchFilter(tag: tag.id))
        }
        print("tag rows", w.visible.count)
        precondition(!w.visible.isEmpty)
        measure("saved", 1) { _ in w.openNamedView("search." + saved.id, criteria: saved.filter!) }
        #if TASKS
          for s in Scope.allCases { measure(s.rawValue, 1) { _ in w.browse(s) } }
        #else
          #if NOTES
            measure("pinned", 1) { _ in w.browse(criteria: SearchFilter(starred: true)) }
          #endif
          measure("Trash", 1) { _ in w.browse(.trash) }
        #endif
        measure("return all", 1) { _ in all() }
      }
      measure("record", 6) { i in
        #if JOURNAL
          w.selectEntry(records[i])
        #else
          w.selected = records[i].id
        #endif
      }
    }
    if run("split") {
      #if JOURNAL
        measure("history toggle", 6) { _ in w.history.toggle() }
      #else
        #if TASKS
          precondition(w.secondPane == nil, "Expected an unsplit window")
          measure("prepare", 1) { _ in w.selected = nil }
        #else
          if env["HARU_HIDE_INDEX"] == "1" {
            measure("hide index", 1) { _ in w.hiddenIndex = true }
          }
          let long = w.items.filter { $0.body.utf8.count > 1000 && !$0.trashed }
          let ranks = Dictionary(uniqueKeysWithValues: w.visible.enumerated().map { ($1.id, $0) })
          print("split targets", long.prefix(5).map { ranks[$0.id] ?? -1 })
          measure("prepare", 1) { _ in w.selected = long[0].id }
        #endif
        for round in 0..<rounds {
          #if NOTES
            if round > 0 { measure("prepare", 1) { _ in w.selected = long[0].id } }
          #endif
          measure("split open", 1) { _ in w.toggleSplit() }
          #if TASKS
            measure("split switch", 4) { i in
              w.secondPane!.browse(i.isMultiple(of: 2) ? .today : .all)
            }
          #else
            measure("split switch", 4) { i in w.selected = long[i + 1].id }
          #endif
          if round == 0 {
            #if TASKS
              measure("divider", 6) { i in
                UserDefaults.standard.set(
                  i.isMultiple(of: 2) ? 0.43 : 0.5, forKey: "TaskSplitFraction")
              }
              scroll("left scroll", 300, 900)
            #else
              if let split = descendants(window.contentView!).compactMap({ $0 as? NSSplitView })
                .last
              {
                measure("divider", 6) { i in
                  split.setPosition(
                    split.bounds.width * (i.isMultiple(of: 2) ? 0.43 : 0.5), ofDividerAt: 0)
                }
              }
              scroll("left scroll", w.hiddenIndex ? 235 : 580, 1050)
            #endif
            scroll("right scroll", 1050, 1600)
            measure("split resize", 6) { i in
              window.setContentSize(NSSize(width: i.isMultiple(of: 2) ? 1420 : 1560, height: 730))
            }
          }
          measure("split close", 1) { _ in w.toggleSplit() }
        }
      #endif
    }
    if run("views") {
      for _ in 0..<rounds {
        #if TASKS
          for layout in [TaskLayout.board, .matrix, .calendar, .timeline, .projects, .overview] {
            if layout == .overview { measure("project", 1) { _ in group() } }
            measure(layout.rawValue, 1) { _ in
              if layout == .projects { w.openPortfolio() } else { w.layout = layout }
            }
            precondition(w.layout == layout)
          }
          measure("portfolio return", 1) { _ in all() }
          if w.layout != .list { measure("List", 1) { _ in w.layout = .list } }
        #elseif NOTES
          measure("gallery", 1) { _ in w.gallery = true }
          measure("list", 1) { _ in w.gallery = false }
          if w.selected != records[0].id {
            measure("board select", 1) { _ in w.selected = records[0].id }
          }
          measure("whiteboard", 2) { _ in w.toggleBoard(records[0].id) }
        #else
          for mode in [JournalViewMode.calendar, .media, .maps, .timeline] {
            measure(mode.rawValue, 1) { _ in w.chooseMode(mode) }
          }
        #endif
      }
    }
    if run("endurance") {
      for _ in 0..<(Int(env["HARU_BLOCKS"] ?? "") ?? 10) {
        measure("alternate", 20) { i in if i.isMultiple(of: 2) { group() } else { all() } }
      }
    }
    if run("graph") {
      #if TASKS
        measure("graph", 1) { _ in w.layout = .graph }
      #elseif NOTES
        measure("graph", 1) { _ in w.openGraphTarget = records[0].id }
      #endif
    }
  }
}
