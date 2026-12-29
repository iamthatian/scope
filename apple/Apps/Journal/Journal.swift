import SwiftUI

struct Product: View {
  static let kind = Kind.journal
  static let width: CGFloat = 1140
  @ObservedObject var w: AppModel
  @AppStorage("JournalSidebarVisible") private var sidebarVisible = true
  @AppStorage("JournalRightSidebarVisible") private var rightSidebarVisible = false
  @SwiftUI.State private var rightSidebarTab: JournalRightTab = .details
  @SwiftUI.State private var openedEntryID: UUID?

  private var sidebarTopControls: some View {
    WindowChrome.LeadingGroup(
      sidebarVisible: sidebarVisible,
      onToggleSidebar: {
        withAnimation(.snappy(duration: 0.2)) { sidebarVisible.toggle() }
      },
      canGoBack: w.canGoBack || openedEntryID != nil,
      canGoForward: w.canGoForward,
      onBack: {
        if w.canGoBack {
          w.travel(back: true, in: w.visible)
        } else if openedEntryID != nil {
          openedEntryID = nil
        }
      },
      onForward: { w.travel(back: false, in: w.visible) },
      searchActive: w.paletteMode == .search,
      searchLabel: String(localized: "Search journal"),
      tint: Kind.journal.tint,
      onSearch: { w.openPalette(.search) }
    )
  }

  private var rightSidebarToggle: some View {
    WindowChrome.TrailingGroup(
      rightSidebarVisible: rightSidebarVisible,
      onToggleRightSidebar: {
        withAnimation(.snappy(duration: 0.2)) { rightSidebarVisible.toggle() }
      }
    )
  }

  private func handleJournalViewSearch(_ action: SearchAction) -> Bool {
    let rows = w.visible
    switch action {
    case .next:
      guard !rows.isEmpty else { return true }
      if let current = w.selected, let idx = rows.firstIndex(where: { $0.id == current }) {
        w.selected = rows[min(rows.count - 1, idx + 1)].id
      } else {
        w.selected = rows[0].id
      }
      return true
    case .previous:
      guard !rows.isEmpty else { return true }
      if let current = w.selected, let idx = rows.firstIndex(where: { $0.id == current }) {
        w.selected = rows[max(0, idx - 1)].id
      } else {
        w.selected = rows[0].id
      }
      return true
    case .submit:
      if let target = w.selected.flatMap({ id in rows.first { $0.id == id } }) ?? rows.first {
        w.selectEntry(target)
        openedEntryID = target.id
      }
      w.closeViewSearch()
      return true
    case .dismiss:
      w.closeViewSearch()
      return true
    case .refocus:
      w.viewSearchFocusNonce &+= 1
      return true
    case .submitInSplit:
      return false
    }
  }

  var body: some View {
    HStack(spacing: 0) {
      if sidebarVisible {
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: 4) {
            sidebarTopControls
            Spacer()
          }
          .padding(.leading, WindowChrome.trafficLightClearance)
          .padding(.trailing, 10)
          .frame(height: WindowChrome.barHeight)

          JournalSidebar(w: w, onSelectMode: { openedEntryID = nil })
        }
        .frame(width: 230)
        .background(Paper(sidebar: true))
        Divider()
      }

      VStack(spacing: 0) {
        // Minimal edge-anchored window chrome — no enclosing background or horizontal divider.
        WindowChrome.EdgeRow(
          leadingCollapsed: !sidebarVisible,
          leading: {
            if !sidebarVisible {
              sidebarTopControls
            }
          },
          trailing: {
            HStack(spacing: 4) {
              if w.viewSearchActive && openedEntryID == nil {
                HaruCollectionSearchBar(
                  query: $w.viewSearchQuery,
                  matchCount: w.visible.count,
                  focusNonce: w.viewSearchFocusNonce,
                  placeholder: "Find in journal…",
                  tint: Kind.journal.tint,
                  width: 204,
                  onCommand: { action in handleJournalViewSearch(action) },
                  onClose: { w.closeViewSearch() }
                )
              }
              if w.scope != .trash {
                ChromeIconButton(
                  systemImage: "square.and.pencil",
                  label: "New Entry",
                  command: .newJournalEntry,
                  active: false,
                  tint: Kind.journal.tint
                ) {
                  w.create(today: true)
                  openedEntryID = w.selected
                }
              }
              if !rightSidebarVisible {
                rightSidebarToggle
              }
            }
          }
        )

        Group {
          if let entryID = openedEntryID, w.item(entryID) != nil {
            JournalEditorPane(w: w, showNewEntryButton: false)
          } else if w.scope == .trash {
            HaruTrashView(library: w)
          } else {
            switch w.viewMode {
            case .timeline:
              JournalTimeline(w: w) { entry in
                w.selectEntry(entry)
                openedEntryID = entry.id
              }
            case .calendar:
              JournalCalendar(
                w: w,
                open: { entry in
                  w.selectEntry(entry)
                  openedEntryID = entry.id
                },
                write: { date in
                  w.create(on: date)
                  openedEntryID = w.selected
                }
              )
            case .media:
              JournalMedia(w: w) { entry in
                w.selectEntry(entry)
                openedEntryID = entry.id
              }
            case .maps:
              JournalMaps(w: w) { entry in
                w.selectEntry(entry)
                openedEntryID = entry.id
              }
            }
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Paper())

      if rightSidebarVisible {
        Divider()
        JournalRightSidebar(
          w: w,
          tab: $rightSidebarTab,
          openedEntryID: $openedEntryID,
          onClose: {
            withAnimation(.snappy(duration: 0.2)) { rightSidebarVisible = false }
          }
        )
        .frame(width: 296)
        .background(Paper(sidebar: true))
        .transition(.move(edge: .trailing).combined(with: .opacity))
      }
    }
    .ignoresSafeArea(.container, edges: .top)
    .onAppear {
      if w.scope == .all && w.blankPage == nil && w.filter == SearchFilter() {
        w.history = true
      }
    }
    .onChange(of: w.visitNumber) {
      openedEntryID = w.returningToList ? nil : w.selected
    }
    .onChange(of: openedEntryID) { w.showingDetail = openedEntryID != nil }
    .onChange(of: w.viewMode) {
      if w.reviewTarget == nil && !w.showingDetail { openedEntryID = nil }
    }
    .onChange(of: w.viewportRevision) {
      if w.reviewTarget == nil { openedEntryID = nil }
    }
    .onChange(of: w.blankPage?.id) { _, newID in
      if let newID { openedEntryID = newID }
    }
    .onChange(of: w.reviewTarget, initial: true) { _, target in
      if let target {
        openedEntryID = target
        DispatchQueue.main.async {
          if w.reviewTarget == target { w.reviewTarget = nil }
        }
      }
    }
  }
}

private enum JournalRightTab: String, CaseIterable, Hashable {
  case details = "Details"
  case calendar = "Calendar"
  case insights = "Insights"
}

private struct JournalRightSidebar: View {
  @ObservedObject var w: Diary
  @Binding var tab: JournalRightTab
  @Binding var openedEntryID: UUID?
  let onClose: () -> Void
  @SwiftUI.State private var calendarDate = Date()

  private var activeEntry: Entry? {
    if let id = openedEntryID, let row = w.item(id) { return row }
    return w.item(w.selected)
  }

  private var recentEntriesCount: Int {
    let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
    return w.items.filter { !$0.trashed && $0.date >= cutoff }.count
  }

  var body: some View {
    VStack(spacing: 0) {
      ContextHeader(
        items: JournalRightTab.allCases.map { .init($0, title: $0.rawValue) },
        selection: $tab,
        tint: Kind.journal.tint,
        onClose: onClose
      )

      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          switch tab {
          case .details:
            if let entry = activeEntry {
              VStack(alignment: .leading, spacing: 8) {
                Text(entry.date.formatted(date: .complete, time: .shortened))
                  .font(.headline)
                if let stats = Writing.statistics(entry.body) {
                  Text("\(stats.words) words")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                if let journalID = entry.collectionID {
                  Label(w.catalog.label(journalID), systemImage: "book.closed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
              }
              .padding(12)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(Paper(), in: .rect(cornerRadius: 10))
              .overlay(
                RoundedRectangle(cornerRadius: 10).stroke(HaruColors.primaryTone(opacity: 0.07), lineWidth: 1)
              )
            } else {
              Text("Select a journal entry to see its details.")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          case .calendar:
            let entryDays = Set(
              w.items.filter { !$0.trashed }.map { Calendar.current.startOfDay(for: $0.date) }
            )
            HaruEmbeddedCalendar(
              selection: $calendarDate,
              dayDecoration: { day in
                entryDays.contains(Calendar.current.startOfDay(for: day)) ? .dot() : nil
              }
            ) { next in
              w.day = next
              if let match = w.items.first(where: {
                !$0.trashed && Calendar.current.isDate($0.date, inSameDayAs: next)
              }) {
                w.selectEntry(match)
                openedEntryID = match.id
              }
            }
          case .insights:
            HStack(spacing: 8) {
              VStack(alignment: .leading, spacing: 2) {
                Text("\(w.journalCounts.total)")
                  .font(.system(size: 24, weight: .semibold).monospacedDigit())
                Text("Total entries")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(10)
              .background(HaruColors.primaryTone(opacity: 0.04), in: .rect(cornerRadius: 8))

              VStack(alignment: .leading, spacing: 2) {
                Text("\(recentEntriesCount)")
                  .font(.system(size: 24, weight: .semibold).monospacedDigit())
                Text("Last 30 days")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(10)
              .background(HaruColors.primaryTone(opacity: 0.04), in: .rect(cornerRadius: 8))
            }
          }
        }
        .padding(14)
      }
    }
  }
}

// MARK: - JournalSidebar (Arc-style 2x2 View Quadrants + Journals Collection)

struct JournalSidebar: View {
  @ObservedObject var w: Diary
  var onSelectMode: () -> Void = {}
  @SwiftUI.State private var renamingJournal: CollectionRecord?
  @SwiftUI.State private var renameText = ""
  @SwiftUI.State private var deletingJournal: CollectionRecord?
  @SwiftUI.State private var creatingJournal = false
  @SwiftUI.State private var newJournalName = ""

  private var journals: [CollectionRecord] {
    w.catalog.groups(.journal)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      // Arc-style 2x2 quadrant grid for Timeline, Calendar, Media, Maps
      LazyVGrid(
        columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
        spacing: 8
      ) {
        ForEach(JournalViewMode.allCases) { mode in
          let active = w.scope == .all && w.viewMode == mode
          Button {
            w.chooseMode(mode)
            onSelectMode()
          } label: {
            VStack(alignment: .leading, spacing: 6) {
              Image(systemName: mode.icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(active ? HaruColors.onPrimaryAction : Kind.journal.tint)
              Text(mode.rawValue)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? HaruColors.onPrimaryAction : .primary)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .background(
              active ? AnyShapeStyle(Kind.journal.stamp) : AnyShapeStyle(HaruColors.primaryTone(opacity: 0.055)),
              in: .rect(cornerRadius: 11)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 11)
                .stroke(
                  active ? Color.clear : HaruColors.primaryTone(opacity: 0.07),
                  lineWidth: 1)
            )
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .haruTooltip(mode.rawValue)
          .haruContextMenu {
            HaruButton("Use as Default for Journals") {
              w.chooseMode(mode)
              w.useViewAsDefault()
            }
            HaruButton("Reset View to Default") { w.resetView() }
          }
        }
      }
      .padding(.horizontal, 12)
      .padding(.top, 12)

      Divider()
        .padding(.horizontal, 12)

      // Journals collection section with inline + button (scopes all four views)
      SidebarOutline(items: journalItems, spacing: 4, inset: 10)

      VStack(alignment: .leading, spacing: 2) {
        Divider().padding(.horizontal, 12).padding(.bottom, 4).opacity(0.45)
        SidebarFooter(String(localized: "Trash"), icon: "trash", style: .journal, tint: Kind.journal.tint,
          selected: w.scope == .trash, drop: trashDroppedEntries) {
          w.browse(.trash)
          onSelectMode()
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
      }
    }
    .background(Paper(sidebar: true))
    .alert("New Journal", isPresented: $creatingJournal) {
      TextField("Journal name", text: $newJournalName)
      Button("Create") {
        let trimmed = newJournalName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let record = CollectionRecord(kind: .journal, name: trimmed)
        _ = w.saveGroup(record)
      }
      Button("Cancel", role: .cancel) {}
    }
    .alert("Rename Journal", isPresented: Binding(
      get: { renamingJournal != nil },
      set: { if !$0 { renamingJournal = nil } }
    )) {
      TextField("Journal name", text: $renameText)
      Button("Save") {
        if let journal = renamingJournal {
          _ = w.renameJournal(journal, to: renameText)
        }
        renamingJournal = nil
      }
      Button("Cancel", role: .cancel) { renamingJournal = nil }
    }
    .confirmationDialog(
      "Delete \"\(deletingJournal?.name ?? "Journal")\"?",
      isPresented: Binding(
        get: { deletingJournal != nil },
        set: { if !$0 { deletingJournal = nil } }
      ),
      titleVisibility: .visible
    ) {
      Button("Delete Journal", role: .destructive) {
        if let journal = deletingJournal {
          _ = w.deleteJournal(journal)
        }
        deletingJournal = nil
      }
      Button("Cancel", role: .cancel) { deletingJournal = nil }
    } message: {
      let count = deletingJournal.map { j in
        w.journalCounts.byJournal[j.id, default: 0]
      } ?? 0
      if count > 0 {
        Text(
          "This journal and its \(count) \(count == 1 ? "entry" : "entries") will be moved to Trash."
        )
      } else {
        Text("This journal will be moved to Trash.")
      }
    }
  }

  private var journalItems: [SidebarItem] {
    let tint = Kind.journal.tint
    var heading = SidebarItem("heading", String(localized: "Journals"), style: .journalHeading)
    heading.add = .init(label: String(localized: "New Journal")) {
      newJournalName = ""
      creatingJournal = true
    }
    var all = SidebarItem("all", String(localized: "All Journals"), icon: "books.vertical",
      style: .journal, tint: tint, selected: w.scope == .all && w.journalID == nil && w.namedView == nil,
      count: w.journalCounts.total) { w.selectJournal(nil) }
    all.drop = { moveDroppedEntries($0, to: nil) }
    var items = [heading, all]
    for saved in w.catalog.groups(.search) {
      if let criteria = saved.filter {
        let id = "search." + saved.id
        items.append(SidebarItem(id, saved.name, icon: "bookmark", style: .journal, tint: tint,
          selected: w.namedView == id) { w.openNamedView(id, criteria: criteria) })
      }
    }
    for tag in w.catalog.groups(.tag) {
      let id = "tag." + tag.id
      items.append(SidebarItem(id, tag.name, icon: "number", style: .journal, tint: tint,
        selected: w.namedView == id) { w.openNamedView(id, criteria: SearchFilter(tag: tag.id)) })
    }
    for group in journals {
      var entry = SidebarItem("journal." + group.id, group.name, icon: "book.closed",
        style: .journal, tint: tint, selected: w.scope == .all && w.journalID == group.id,
        count: w.journalCounts.byJournal[group.id, default: 0]) { w.selectJournal(group.id) }
      entry.actions {
        HaruButton("Rename…", systemImage: "pencil") {
          renameText = group.name
          renamingJournal = group
        }
        Divider()
        HaruButton("Delete Journal…", systemImage: "trash", role: .destructive) { deletingJournal = group }
      }
      entry.drop = { moveDroppedEntries($0, to: group.id) }
      items.append(entry)
    }
    return items
  }

  private func moveDroppedEntries(_ values: [String], to collectionID: String?) -> Bool {
    var moved = false
    for raw in values {
      if let url = URL(string: raw), let id = Kind.journal.entityID(url), let entry = w.item(id) {
        w.moveEntry(entry, to: collectionID)
        moved = true
      }
    }
    return moved
  }

  private func trashDroppedEntries(_ values: [String]) -> Bool {
    var targets: [Entry] = []
    var seen = Set<UUID>()
    for raw in values {
      guard let url = URL(string: raw), let id = Kind.journal.entityID(url),
        let entry = w.item(id), !entry.trashed
      else { continue }
      if w.selecting && w.selection.contains(entry.id) {
        for selectedEntry in w.visible
        where w.selection.contains(selectedEntry.id) && !selectedEntry.trashed {
          if seen.insert(selectedEntry.id).inserted { targets.append(selectedEntry) }
        }
      } else if seen.insert(entry.id).inserted {
        targets.append(entry)
      }
    }
    guard !targets.isEmpty else { return false }
    return w.organize(targets, "trash")
  }
}

// MARK: - JournalTimeline (Chronological Entry List)

struct JournalTimeline: View {
  @ObservedObject var w: Diary
  let open: (Entry) -> Void

  var body: some View {
    let rows = w.visible
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        Text(w.journalID.map { w.catalog.label($0) } ?? String(localized: "Timeline"))
          .font(.title2.bold())
        Spacer()
        Button {
          w.openPalette(.search)
        } label: {
          Image(systemName: "magnifyingglass")
            .foregroundStyle(w.paletteMode == .search ? Kind.journal.tint : .secondary)
            .haruToolPill(active: w.paletteMode == .search, tint: Kind.journal.tint)
        }
        .buttonStyle(.plain)
        .haruTooltip(command: .search, title: String(localized: "Search journal"))
        .accessibilityLabel("Search journal")
        if w.scope != .trash {
          Button {
            w.create(today: true)
          } label: {
            Label("New Entry", systemImage: "square.and.pencil")
              .font(.callout.weight(.medium))
              .haruToolPill(tint: Kind.journal.tint)
          }
          .buttonStyle(.plain)
          .haruTooltip(String(localized: "New Entry"))
          .accessibilityLabel("New Entry")
        }
      }
      ActiveFilters(w: w)

      HStack(spacing: 8) {
        if !w.selecting {
          Text("\(rows.count) entries", comment: "Number of entries in the current view.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        SelectionTools(library: w, rows: rows)
      }
      .frame(minHeight: 24)

      if rows.isEmpty {
        ContentUnavailableView {
          Label(
            w.scope == .trash
              ? (w.query.isEmpty ? "Recently Deleted is empty" : "No matching entries")
              : (w.filter != SearchFilter() || !w.query.isEmpty ? "No matching entries" : "No entries yet"),
            systemImage: w.scope == .trash ? "trash" : "book"
          )
        } actions: {
          if w.scope == .trash {
            HaruButton("Back to journals") { w.browse(.all) }
          } else if w.filter != SearchFilter() || !w.query.isEmpty {
            HaruButton("Clear filters") {
              w.filter = SearchFilter()
              w.searchText = ""
              w.browse(.all)
            }
          } else {
            HaruButton("New Entry") { w.create(today: true) }
              .buttonStyle(.borderedProminent)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        LibraryRows(w: w, rows: rows, open: { entry in
          if !NSEvent.modifierFlags.intersection([.shift, .command]).isEmpty {
            w.choose(entry.id, in: w.visible)
          } else {
            if w.selecting { w.endSelection() }
            open(entry)
          }
        }, actions: { AnyView(entryContextMenu(for: $0)) })
          .floatingSelectionBarInset(w.selecting && !w.selection.isEmpty)
      }
    }
    .padding(.horizontal, 24)
    .padding(.vertical, 16)
    .frame(maxWidth: 820)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(
      Paper()
        .contentShape(Rectangle())
        .onTapGesture {
          if w.selecting { w.endSelection() }
        }
    )
    .overlay(alignment: .bottom) {
      if w.scope != .trash {
        SuiteFloatingSelectionBar(library: w, rows: rows)
          .animation(.snappy(duration: 0.22), value: w.selecting)
      }
    }
    .onKeyPress(.delete) {
      guard !w.selecting, let id = w.selected, let row = w.item(id), !row.trashed else {
        return .ignored
      }
      w.trash(row)
      return .handled
    }
  }

  @ViewBuilder
  private func entryContextMenu(for entry: Entry) -> some View {
    if entry.trashed {
      HaruButton("Restore Entry", systemImage: "arrow.uturn.backward") {
        w.trash(entry)
      }
    } else {
      HaruActionGroup("Move to Journal", systemImage: "folder") {
        Button {
          w.moveEntry(entry, to: nil)
        } label: {
          if entry.collectionID == nil {
            Label("No Journal", systemImage: "checkmark")
          } else {
            Text("No Journal")
          }
        }
        .haruTooltip(String(localized: "No Journal"))
        Divider()
        ForEach(w.catalog.groups(.journal)) { group in
          Button {
            w.moveEntry(entry, to: group.id)
          } label: {
            if entry.collectionID == group.id {
              Label(group.name, systemImage: "checkmark")
            } else {
              Text(group.name)
            }
          }
          .haruTooltip(group.name)
        }
      }
      Divider()
      HaruButton("Delete", systemImage: "trash", role: .destructive) {
        w.trash(entry)
      }
    }
  }
}

// MARK: - JournalEditorPane (Editable Title, Date & Time, Inline Metadata Dropdowns, Document)

struct JournalEditorPane: View {
  @ObservedObject var w: Diary
  var showNewEntryButton = true
  @SwiftUI.State private var editingDate = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if w.scope == .trash, let row = w.item(w.selected) {
        ItemActions(w: w, row: row)
      }

      if let row = w.item(w.selected) {
        VStack(alignment: .leading, spacing: 10) {
          // Editable entry title + single New Entry action
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            TextField(
              row.date.formatted(date: .long, time: .omitted),
              text: Binding(
                get: { w.item(row.id)?.title ?? "" },
                set: { newValue in
                  let trimmed = newValue.trimmingCharacters(in: .newlines)
                  w.binding(row, \.title).wrappedValue = trimmed.isEmpty ? nil : trimmed
                })
            )
            .textFieldStyle(.plain)
            .font(.system(size: 28, weight: .bold))
            .disabled(row.trashed)
            .accessibilityLabel("Entry title")

            if showNewEntryButton && w.scope != .trash {
              Button {
                w.create(today: true)
              } label: {
                Image(systemName: "square.and.pencil")
                  .haruToolPill(tint: Kind.journal.tint)
              }
              .buttonStyle(.plain)
              .haruTooltip(String(localized: "New Entry"))
              .accessibilityLabel("New Entry")
            }
          }

          // Independently editable date & time
          Button {
            editingDate.toggle()
          } label: {
            HStack(spacing: 6) {
              Text(row.date, format: .dateTime.weekday(.wide).month(.wide).day().year())
              Text("·")
              Text(row.date, style: .time)
              Image(systemName: "chevron.down")
                .font(.caption2)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
          .disabled(row.trashed)
          .haruTooltip(String(localized: "Change entry date and time"))
          .haruAnchoredPopover(id: "journal-entry-date-\(row.id)", isPresented: $editingDate, edge: .bottom) {
            HaruDatePickerContent(
              selectedDate: row.date,
              configuration: HaruDatePickerConfiguration(
                allowsClearing: false,
                allowsTime: true,
                allowsNaturalLanguage: true,
                presets: HaruDatePreset.journalPresets,
                dismissOnSelect: false
              ),
              onDismiss: { editingDate = false },
              onSelect: { date in
                w.binding(row, \.date).wrappedValue = date
                w.day = date
              }
            )
          }

          // Compact independent metadata dropdowns (Mood, Activities, Location)
          if row.revision > 0 || !row.body.isEmpty || row.hasCustomTitle {
            EntryMetadataBar(w: w, row: row)
          }
        }
        .padding(.bottom, 4)

        Manuscript(w: w, row: row).id(row.id)
      } else if w.scope == .trash {
        ContentUnavailableView {
          Label(w.query.isEmpty ? "Recently Deleted is empty" : "No matching entries", systemImage: "trash")
        } actions: {
          HaruButton("Back to journals") { w.browse(.all) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ContentUnavailableView {
          Label(
            w.filter != SearchFilter() || !w.query.isEmpty ? "No matching entries" : "No entry selected",
            systemImage: "book"
          )
        } actions: {
          if w.filter != SearchFilter() || !w.query.isEmpty {
            HaruButton("Clear filters") {
              w.filter = SearchFilter()
              w.searchText = ""
              w.browse(.all)
            }
          } else {
            HaruButton("New Entry") { w.create(today: true) }
              .buttonStyle(.borderedProminent)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .padding(.vertical, 20)
    .padding(.horizontal, 28)
    .frame(maxWidth: 820)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(Paper())
  }
}
