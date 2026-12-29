import Foundation
import SwiftUI

func Paper() -> Color { .clear }

private func check(_ condition: Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
  if !condition {
    fputs("FAIL \(file):\(line): \(message)\n", stderr)
    exit(1)
  }
}

private func makeItem(
  _ id: String,
  _ title: String,
  subtitle: String? = nil,
  kind: PaletteItemKind,
  keywords: [String] = [],
  identifiers: [String] = [],
  isContextual: Bool = false
) -> PaletteItem {
  PaletteItem(
    id: id,
    title: title,
    subtitle: subtitle,
    kind: kind,
    keywords: keywords,
    identifiers: identifiers,
    isContextual: isContextual,
    action: .execute {}
  )
}

@main
struct PaletteTests {
  static func main() {
    testStateAEmptyCommandMode()
    testStateBUnifiedTyping()
    testStateCNoCommandsMatch()
    testSearchModeExcludesCommands()
    testSixTierRankingAndTodayNoteVsNavigation()
    testFuzzyMatchingAndDeduplication()
    testAsyncSelectionPreservation()
    print("PASS PaletteTests")
  }

  // State A: Opening ⌘K shows only actions & navigation, no recent items or search clutter
  static func testStateAEmptyCommandMode() {
    let commands = [
      PaletteSection(id: "actions", title: "Actions", items: [
        makeItem("cmd.new", "New task", kind: .action),
      ]),
      PaletteSection(id: "navigation", title: "Navigation", items: [
        makeItem("nav.inbox", "Go to inbox", kind: .navigation),
      ]),
    ]
    let recent = [
      PaletteSection(id: "recent", title: "Recent", items: [
        makeItem("recent.1", "Recent task", kind: .item),
      ]),
    ]

    let merged = PaletteMerger.merge(
      mode: .command,
      query: "",
      commandSections: commands,
      syncSearchSections: recent,
      asyncSearchSections: [],
      showAllAction: {}
    )

    check(merged.map(\.id) == ["actions", "navigation"], "State A should show only actions and navigation")
    check(merged.flatMap(\.items).allSatisfy { $0.id != "recent.1" }, "State A must not show recent items")
    check(merged.flatMap(\.items).allSatisfy { $0.kind != .showAllSearch }, "State A must not show footer search item")
  }

  // State B: Typing in ⌘K reveals commands + content together with "Search all content for …"
  static func testStateBUnifiedTyping() {
    let commands = [
      PaletteSection(id: "actions", title: "Actions", items: [
        makeItem("cmd.project", "Change project design", kind: .action, isContextual: true),
      ]),
    ]
    let syncSearch = [
      PaletteSection(id: "projects", title: "Projects", items: [
        makeItem("proj.1", "Design system", kind: .item),
      ]),
      PaletteSection(id: "tasks", title: "Tasks", items: [
        makeItem("task.1", "Refine search design", kind: .item),
      ]),
    ]

    let merged = PaletteMerger.merge(
      mode: .command,
      query: "design",
      commandSections: commands,
      syncSearchSections: syncSearch,
      asyncSearchSections: [],
      showAllAction: {}
    )

    check(merged.map(\.id) == ["actions", "projects", "tasks", PaletteMerger.showAllSectionID],
          "State B should order contextual action -> projects -> tasks -> footer, got \(merged.map(\.id))")
    check(merged.last?.items.first?.title == "Search all content for “design”",
          "State B footer should say Search all content for “design”")
  }

  // State C: When no commands match, palette becomes a search interface cleanly
  static func testStateCNoCommandsMatch() {
    let syncSearch = [
      PaletteSection(id: "notes", title: "Notes", items: [
        makeItem("note.1", "Replication architecture", kind: .item),
        makeItem("note.2", "CRDT replication", kind: .item),
      ]),
    ]
    let asyncSearch = [
      PaletteSection(id: "content", title: "Content matches", items: [
        makeItem("note.3", "Storage design", subtitle: "The replication layer ensures convergence…", kind: .contentMatch),
      ]),
    ]

    let merged = PaletteMerger.merge(
      mode: .command,
      query: "replication",
      commandSections: [],
      syncSearchSections: syncSearch,
      asyncSearchSections: asyncSearch,
      showAllAction: {}
    )

    check(merged.map(\.id) == ["notes", "content", PaletteMerger.showAllSectionID],
          "State C should show Notes -> Content matches -> Show all, got \(merged.map(\.id))")
    check(merged.last?.items.first?.title == "Show all search results",
          "State C footer should say Show all search results")
  }

  // ⇧⌘F mode: never includes commands
  static func testSearchModeExcludesCommands() {
    let commands = [
      PaletteSection(id: "actions", title: "Actions", items: [
        makeItem("cmd.new", "New note", kind: .action),
      ]),
    ]
    let syncSearch = [
      PaletteSection(id: "notes", title: "Notes", items: [
        makeItem("note.1", "New note draft", kind: .item),
      ]),
    ]

    let merged = PaletteMerger.merge(
      mode: .search,
      query: "New note",
      commandSections: commands,
      syncSearchSections: syncSearch,
      asyncSearchSections: [],
      showAllAction: {}
    )

    check(merged.flatMap(\.items).allSatisfy { $0.id != "cmd.new" },
          "Search mode (⇧⌘F) must not include commands")
    check(merged.first?.items.first?.id == "note.1", "Search mode should show matching content first")
  }

  // 6-tier ranking ladder including the spec's "Today" note vs "Go to today" navigation
  static func testSixTierRankingAndTodayNoteVsNavigation() {
    // Case 1: Searching "Today" when there is a note titled "Today" and navigation "Go to today"
    let navSection = PaletteSection(id: "navigation", title: "Navigation", items: [
      makeItem("nav.today", "Go to today", kind: .navigation, keywords: ["today"]),
    ])
    let notesSection = PaletteSection(id: "notes", title: "Notes", items: [
      makeItem("note.today", "Today", kind: .item),
      makeItem("note.other", "Today's meeting notes", kind: .item),
    ])
    let contentSection = PaletteSection(id: "content", title: "Content matches", items: [
      makeItem("note.body", "Weekly review", subtitle: "Reviewed today's progress", kind: .contentMatch),
    ])

    let merged = PaletteMerger.merge(
      mode: .command,
      query: "Today",
      commandSections: [navSection],
      syncSearchSections: [notesSection],
      asyncSearchSections: [contentSection],
      showAllAction: {}
    )

    check(merged.first?.id == "notes",
          "Exact note title 'Today' (Tier 2) must rank above 'Go to today' navigation (Tier 4), got \(merged.map(\.id))")
    check(merged.first?.items.first?.id == "note.today",
          "Exact title 'Today' must be first item in Notes")
    check(merged.last?.id == PaletteMerger.showAllSectionID,
          "Show all search results (Tier 6) must be last")

    // Case 2: Exact matching command (Tier 1) beats exact item title (Tier 2)
    let exactCmd = makeItem("cmd.focus", "Start focus", kind: .action)
    let exactItem = makeItem("task.focus", "Start focus", kind: .item)
    let ctxCmd = makeItem("cmd.ctx", "Start focus timer", kind: .action, isContextual: true)
    let navCmd = makeItem("nav.focus", "Go to focus", kind: .navigation)
    let contentHit = makeItem("task.body", "Afternoon plan", subtitle: "Start focus at 2pm", kind: .contentMatch)
    let showAll = makeItem("all", "Show all", kind: .showAllSearch)

    let r1 = PaletteRanker.rank(item: exactCmd, query: "Start focus", order: 0)
    let r2 = PaletteRanker.rank(item: exactItem, query: "Start focus", order: 1)
    let r3 = PaletteRanker.rank(item: ctxCmd, query: "Start focus", order: 2)
    let r4 = PaletteRanker.rank(item: navCmd, query: "Start focus", order: 3)
    let r5 = PaletteRanker.rank(item: contentHit, query: "Start focus", order: 4)
    let r6 = PaletteRanker.rank(item: showAll, query: "Start focus", order: 5)

    check(r1.tier == 1 && r2.tier == 2 && r3.tier == 3 && r4.tier == 4 && r5.tier == 5 && r6.tier == 6,
          "Tiers should be 1..6, got \(r1.tier), \(r2.tier), \(r3.tier), \(r4.tier), \(r5.tier), \(r6.tier)")
    check(r1 < r2 && r2 < r3 && r3 < r4 && r4 < r5 && r5 < r6,
          "Ranks must strictly follow Tier 1 < 2 < 3 < 4 < 5 < 6")
  }

  static func testFuzzyMatchingAndDeduplication() {
    check(PaletteMatcher.match(query: "newt", candidate: "New task") != nil,
          "Fuzzy subsequence should match 'newt' -> 'New task'")
    check(PaletteMatcher.match(query: "foc", candidate: "Start focus") == .wordPrefix,
          "'foc' should match 'Start focus' as wordPrefix")

    // Sync title match without snippet + async hit with same ID and snippet -> deduplicated & enriched
    let sync = [
      PaletteSection(id: "notes", title: "Notes", items: [
        makeItem("note.1", "Design doc", subtitle: nil, kind: .item),
      ]),
    ]
    let asyncHits = [
      PaletteSection(id: "notes", title: "Notes", items: [
        makeItem("note.1", "Design doc", subtitle: "Architecture overview…", kind: .item),
      ]),
    ]
    let merged = PaletteMerger.merge(
      mode: .command,
      query: "design",
      commandSections: [],
      syncSearchSections: sync,
      asyncSearchSections: asyncHits,
      showAllAction: nil
    )
    let items = merged.flatMap(\.items)
    check(items.count == 1, "Duplicate IDs across sync and async must be deduplicated")
    check(items.first?.subtitle == "Architecture overview…", "Async snippet should enrich existing sync item")
  }

  // Preserving keyboard selection when asynchronous search results arrive
  static func testAsyncSelectionPreservation() {
    var sel = PaletteSelectionState()
    let initialItems = [
      makeItem("cmd.1", "Start focus", kind: .action),
      makeItem("nav.1", "Go to today", kind: .navigation),
      makeItem(PaletteMerger.showAllItemID, "Search all content", kind: .showAllSearch),
    ]
    sel.reset(for: initialItems)
    check(sel.selectedID == "cmd.1", "Initial selection should be first item")

    // User arrows down to "nav.1"
    sel.move(by: 1, in: initialItems)
    check(sel.selectedID == "nav.1", "Arrow down should select nav.1")

    // Async results arrive and insert an exact item ABOVE nav.1
    let updatedItems = [
      makeItem("note.exact", "Focus", kind: .item),
      makeItem("cmd.1", "Start focus", kind: .action),
      makeItem("nav.1", "Go to today", kind: .navigation),
      makeItem("content.1", "Deep match", kind: .contentMatch),
      makeItem(PaletteMerger.showAllItemID, "Search all content", kind: .showAllSearch),
    ]
    sel.reconcileAfterAsyncUpdate(items: updatedItems)
    check(sel.selectedID == "nav.1",
          "Keyboard selection MUST remain on nav.1 when async results arrive")

    // Even if user did NOT arrow down, if a real item (cmd.1) was selected, keep cmd.1!
    sel.reset(for: initialItems)
    sel.reconcileAfterAsyncUpdate(items: updatedItems)
    check(sel.selectedID == "cmd.1",
          "Default selected real item MUST NOT jump when async results arrive above it")

    // If ONLY the showAllSearch fallback was present before async hits arrived,
    // and the user did NOT move selection, promote selection to the first real hit.
    let onlyFallback = [
      makeItem(PaletteMerger.showAllItemID, "Show all search results", kind: .showAllSearch),
    ]
    sel.reset(for: onlyFallback)
    let withAsyncContent = [
      makeItem("content.1", "Storage design", kind: .contentMatch),
      makeItem(PaletteMerger.showAllItemID, "Show all search results", kind: .showAllSearch),
    ]
    sel.reconcileAfterAsyncUpdate(items: withAsyncContent)
    check(sel.selectedID == "content.1",
          "Fallback showAllSearch should yield to first arriving content hit when user hasn't navigated")

    // If user explicitly hovered/selected showAllSearch, preserve it even when hits arrive.
    sel.reset(for: onlyFallback)
    sel.hover(PaletteMerger.showAllItemID)
    sel.reconcileAfterAsyncUpdate(items: withAsyncContent)
    check(sel.selectedID == PaletteMerger.showAllItemID,
          "Explicitly selected showAllSearch must be preserved when async hits arrive")
  }
}
