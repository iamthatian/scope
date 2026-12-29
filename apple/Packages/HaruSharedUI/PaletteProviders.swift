import SwiftUI
#if os(macOS)
  import AppKit
#endif

// MARK: - Shared Helpers

private func paletteMatches(_ query: String, _ candidates: String...) -> Bool {
  PaletteMatcher.matches(query, candidates: candidates)
}

private func cleanSnippet(_ raw: String?) -> String? {
  guard let raw else { return nil }
  let cleaned = raw
    .replacingOccurrences(of: "\u{fffc}", with: "")
    .replacingOccurrences(of: "\n", with: " ")
    .trimmingCharacters(in: .whitespacesAndNewlines)
  return cleaned.isEmpty ? nil : cleaned
}

@MainActor
private func openAppSettings(_ library: AppModel) {
  #if os(macOS)
    NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
  #else
    library.preferences = true
  #endif
}

#if os(macOS)
  @MainActor
  func activeListTextView() -> ListTextView? {
    guard let window = NSApp.keyWindow else { return nil }
    if let tv = window.firstResponder as? ListTextView { return tv }
    func findTextView(in view: NSView) -> ListTextView? {
      if let tv = view as? ListTextView, !tv.isHiddenOrHasHiddenAncestor { return tv }
      for sub in view.subviews {
        if let found = findTextView(in: sub) { return found }
      }
      return nil
    }
    return window.contentView.flatMap(findTextView(in:))
  }
#endif

// MARK: - Notes Providers

#if NOTES
  @MainActor
  struct NotesCommandProvider: CommandProvider {
    let w: Notebook
    var onOpenNote: ((UUID) -> Void)? = nil

    func sections(for query: String) -> [PaletteSection] {
      let currentNote = w.item(w.selected).flatMap { $0.trashed ? nil : $0 }
      var actions: [PaletteItem] = []

      if paletteMatches(query, "New note", "Create note") {
        actions.append(
          PaletteItem(
            id: "notes.new",
            title: "New note",
            icon: "square.and.pencil",
            shortcut: "⌘N",
            kind: .action,
            keywords: ["Create note"],
            action: .execute { [w, onOpenNote] in
              w.create()
              if let id = w.selected { onOpenNote?(id) }
            }
          )
        )
      }

      if paletteMatches(query, "New folder", "Create folder") {
        actions.append(
          PaletteItem(
            id: "notes.newFolder",
            title: "New folder",
            icon: "folder.badge.plus",
            kind: .action,
            keywords: ["Create folder"],
            action: .drillIn(
              .prompt(title: "New folder", placeholder: "Folder name…", submitLabel: "Create") {
                [w] name in
                if let folder = w.createFolder(named: name) {
                  w.browse(.all, group: folder.id)
                }
              }
            )
          )
        )
      }

      if let note = currentNote {
        if paletteMatches(query, "Move note", "Move to folder", "Folder") {
          actions.append(
            PaletteItem(
              id: "notes.move",
              title: "Move note",
              icon: "folder",
              kind: .action,
              keywords: ["Move to folder", "Folder"],
              isContextual: true,
              action: .drillIn(
                .list(title: "Move note to…", placeholder: "Find folder…") { [w] folderQuery in
                  var items: [PaletteItem] = []
                  if paletteMatches(folderQuery, "Unfiled", "All notes", "No folder") {
                    items.append(
                      PaletteItem(
                        id: "notes.move.unfiled",
                        title: "Unfiled",
                        detail: note.collectionID == nil ? "Current" : nil,
                        icon: "tray",
                        kind: .item,
                        action: .execute { w.assign(note, to: nil) }
                      )
                    )
                  }
                  for folder in w.folderRecords
                  where paletteMatches(folderQuery, folder.name, w.catalog.label(folder.id)) {
                    items.append(
                      PaletteItem(
                        id: "notes.move.\(folder.id)",
                        title: w.catalog.label(folder.id),
                        detail: note.collectionID == folder.id ? "Current" : nil,
                        icon: "folder",
                        kind: .item,
                        action: .execute { w.assign(note, to: folder.id) }
                      )
                    )
                  }
                  return [PaletteSection(id: "folders", title: "", items: items)]
                }
              )
            )
          )
        }

        let pinTitle = note.pinned ? "Unpin note" : "Pin note"
        if paletteMatches(query, pinTitle, "Pin", "Unpin") {
          actions.append(
            PaletteItem(
              id: "notes.pin",
              title: pinTitle,
              icon: note.pinned ? "pin.slash" : "pin",
              kind: .action,
              keywords: ["Pin", "Unpin"],
              isContextual: true,
              action: .execute { [w] in
                w.binding(note, \.pinned).wrappedValue.toggle()
              }
            )
          )
        }

        if note.revision > 0 && paletteMatches(query, "Open whiteboard", "Whiteboard") {
          actions.append(
            PaletteItem(
              id: "notes.whiteboard",
              title: "Open whiteboard",
              icon: "rectangle.on.rectangle.angled",
              kind: .action,
              keywords: ["Whiteboard"],
              isContextual: true,
              action: .execute { [w] in w.openBoard(note) }
            )
          )
        }

        #if os(macOS)
          if note.revision > 0
            && paletteMatches(query, "Toggle note inspector", "Show note inspector", "Hide note inspector", "Note details", "Inspector")
          {
            actions.append(
              PaletteItem(
                id: "notes.inspector",
                title: w.inspecting?.id == note.id ? "Hide note inspector" : "Show note inspector",
                icon: "sidebar.right",
                kind: .action,
                keywords: ["Toggle note inspector", "Note details", "Inspector"],
                isContextual: true,
                action: .execute { [w] in
                  w.inspecting = w.inspecting?.id == note.id ? nil : note
                }
              )
            )
          }

          if note.revision > 0 && paletteMatches(query, "Split editor", "Close split editor", "Close split") {
            actions.append(
              PaletteItem(
                id: "notes.split",
                title: w.splitID == nil ? "Split editor" : "Close split editor",
                icon: "rectangle.split.2x1",
                kind: .action,
                keywords: ["Split editor", "Close split"],
                isContextual: true,
                action: .execute { [w] in w.toggleSplit() }
              )
            )
          }
        #endif

        if paletteMatches(query, "Move note to Trash", "Move to Trash", "Delete note", "Trash") {
          actions.append(
            PaletteItem(
              id: "notes.trash",
              title: "Move note to Trash",
              icon: "trash",
              isDestructive: true,
              kind: .action,
              keywords: ["Move to Trash", "Delete note", "Trash"],
              isContextual: true,
              action: .execute { [w] in w.trash(note) }
            )
          )
        }
      }

      // Contextual formatting commands on macOS when editing a note
      var formatItems: [PaletteItem] = []
      #if os(macOS)
        if currentNote != nil, activeListTextView() != nil {
          for action in WritingAction.all
          where !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && paletteMatches(query, action.title, "Format")
          {
            formatItems.append(
              PaletteItem(
                id: "notes.format.\(action.id)",
                title: action.title,
                icon: action.symbol,
                kind: .action,
                keywords: ["Format"],
                isContextual: true,
                action: .execute {
                  activeListTextView()?.applyStyle(action)
                }
              )
            )
          }
        }
      #endif

      var navigation: [PaletteItem] = []

      if paletteMatches(query, "Go to all notes", "All notes") {
        navigation.append(
          PaletteItem(
            id: "notes.nav.all",
            title: "Go to all notes",
            icon: "note.text",
            kind: .navigation,
            keywords: ["All notes"],
            action: .execute { [w] in
              w.browse(.all)
            }
          )
        )
      }

      if paletteMatches(query, "Go to pinned", "Pinned notes") {
        navigation.append(
          PaletteItem(
            id: "notes.nav.pinned",
            title: "Go to pinned",
            icon: "pin",
            kind: .navigation,
            keywords: ["Pinned notes"],
            action: .execute { [w] in
              w.openNamedView("pinned", criteria: SearchFilter(starred: true))
            }
          )
        )
      }

      if let graphFocus = currentNote?.id ?? w.items.first(where: { !$0.trashed && $0.revision > 0 })?.id,
        paletteMatches(query, "Open graph", "Connections", "Graph")
      {
        navigation.append(
          PaletteItem(
            id: "notes.nav.graph",
            title: "Open graph",
            icon: "point.3.connected.trianglepath.dotted",
            kind: .navigation,
            keywords: ["Connections", "Graph"],
            action: .execute { [w] in w.openGraphTarget = graphFocus }
          )
        )
      }

      if paletteMatches(query, "Open attachments", "Attachments", "Browse attachments") {
        navigation.append(
          PaletteItem(
            id: "notes.nav.attachments",
            title: "Open attachments",
            icon: "paperclip",
            kind: .navigation,
            keywords: ["Attachments", "Browse attachments"],
            action: .execute { [w] in w.filesVisible = true }
          )
        )
      }

      #if os(macOS)
        let focusTitle = w.focusMode ? "Exit focus mode" : "Toggle focus mode"
        if paletteMatches(query, focusTitle, "Focus mode") {
          navigation.append(
            PaletteItem(
              id: "notes.nav.focus",
              title: focusTitle,
              icon: w.focusMode
                ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
              kind: .navigation,
              keywords: ["Focus mode"],
              action: .execute { [w] in w.focusMode.toggle() }
            )
          )
        }
      #endif

      if paletteMatches(query, "Go to Trash", "Trash", "Recently deleted") {
        navigation.append(
          PaletteItem(
            id: "notes.nav.trash",
            title: "Go to Trash",
            icon: "trash",
            kind: .navigation,
            keywords: ["Trash", "Recently deleted"],
            action: .execute { [w] in w.browse(.trash) }
          )
        )
      }

      if paletteMatches(query, "Open settings", "Preferences", "Settings") {
        navigation.append(
          PaletteItem(
            id: "notes.nav.settings",
            title: "Open settings",
            icon: "gearshape",
            shortcut: "⌘,",
            kind: .navigation,
            keywords: ["Preferences", "Settings"],
            action: .execute { [w] in openAppSettings(w) }
          )
        )
      }

      var result: [PaletteSection] = []
      if !actions.isEmpty { result.append(PaletteSection(id: "actions", title: "Actions", items: actions)) }
      if !formatItems.isEmpty { result.append(PaletteSection(id: "format", title: "Format", items: formatItems)) }
      if !navigation.isEmpty { result.append(PaletteSection(id: "navigation", title: "Navigation", items: navigation)) }
      return result
    }
  }

  @MainActor
  struct NotesSearchProvider: SearchProvider {
    let w: Notebook
    var onOpenNote: ((UUID) -> Void)? = nil

    var placeholder: String { "Search notes…" }

    func sections(for query: String) -> [PaletteSection] {
      let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.isEmpty {
        let recent = w.recentItems.map { note in
          PaletteItem(
            id: "recent.\(note.id.uuidString)",
            title: note.name,
            detail: note.collectionID.map { w.catalog.label($0) },
            icon: note.pinned ? "pin" : "doc.text",
            kind: .item,
            action: .execute { [w, onOpenNote] in
              w.reveal(note)
              onOpenNote?(note.id)
            }
          )
        }
        return recent.isEmpty ? [] : [PaletteSection(id: "recent", title: "Recent", items: recent)]
      }

      // 1. Instant quick lookup: note titles
      var noteItems: [PaletteItem] = []
      for note in w.items where !note.trashed {
        if PaletteMatcher.match(query: trimmed, candidate: note.name) != nil {
          noteItems.append(
            PaletteItem(
              id: "note.\(note.id.uuidString)",
              title: note.name,
              detail: note.collectionID.map { w.catalog.label($0) },
              icon: note.pinned ? "pin" : "doc.text",
              kind: .item,
              action: .execute { [w, onOpenNote] in
                w.reveal(note)
                w.searchMatchVisit = Library.SearchMatchVisit(record: note.id, query: trimmed)
                onOpenNote?(note.id)
              }
            )
          )
          if noteItems.count >= 12 { break }
        }
      }

      // 2. Folders
      let folderItems = w.folderRecords.filter {
        paletteMatches(trimmed, $0.name, w.catalog.label($0.id))
      }.map { folder in
        PaletteItem(
          id: "folder.\(folder.id)",
          title: w.catalog.label(folder.id),
          icon: "folder",
          kind: .item,
          action: .execute { [w] in
            w.browse(.all, group: folder.id)
          }
        )
      }

      // 3. Whiteboards (title quick lookup)
      var whiteboardItems: [PaletteItem] = []
      for note in w.items where !note.trashed && note.revision > 0 {
        guard let cards = note.board, !cards.isEmpty else { continue }
        if PaletteMatcher.match(query: trimmed, candidate: note.name) != nil {
          whiteboardItems.append(
            PaletteItem(
              id: "board.\(note.id.uuidString)",
              title: note.name,
              detail: note.collectionID.map { w.catalog.label($0) },
              icon: "rectangle.on.rectangle.angled",
              kind: .item,
              action: .execute { [w, onOpenNote] in
                w.reveal(note)
                w.openBoard(note)
                onOpenNote?(note.id)
              }
            )
          )
        }
      }

      var result: [PaletteSection] = []
      if !noteItems.isEmpty { result.append(PaletteSection(id: "notes", title: "Notes", items: noteItems)) }
      if !folderItems.isEmpty { result.append(PaletteSection(id: "folders", title: "Folders", items: folderItems)) }
      if !whiteboardItems.isEmpty {
        result.append(PaletteSection(id: "whiteboards", title: "Whiteboards", items: whiteboardItems))
      }
      return result
    }

    func asyncSections(for query: String) async -> [PaletteSection] {
      let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return [] }

      let hits = await w.paletteSearchAsync(trimmed, limit: 25)
      guard !Task.isCancelled else { return [] }

      var seenIDs = Set<UUID>()
      var titleNoteItems: [PaletteItem] = []
      var contentItems: [PaletteItem] = []

      for hit in hits {
        guard let note = w.item(hit.id), !note.trashed, seenIDs.insert(note.id).inserted else {
          continue
        }
        let snippet = cleanSnippet(hit.snippet) ?? cleanSnippet(note.listPreview(matching: trimmed))
        let isTitleMatch = PaletteMatcher.match(query: trimmed, candidate: note.name) != nil
        let item = PaletteItem(
          id: "note.\(note.id.uuidString)",
          title: note.name,
          subtitle: snippet,
          detail: note.collectionID.map { w.catalog.label($0) },
          icon: note.pinned ? "pin" : "doc.text",
          kind: isTitleMatch ? .item : .contentMatch,
          action: .execute { [w, onOpenNote] in
            w.reveal(note)
            w.searchMatchVisit = Library.SearchMatchVisit(record: note.id, query: trimmed)
            onOpenNote?(note.id)
          }
        )
        if isTitleMatch {
          titleNoteItems.append(item)
        } else {
          contentItems.append(item)
        }
      }

      // Unsaved/local fallback body matches not yet in the Rust index
      if contentItems.count < 12 {
        for note in w.items where !note.trashed && !seenIDs.contains(note.id) {
          if note.body.localizedStandardContains(trimmed) {
            seenIDs.insert(note.id)
            let isTitleMatch = PaletteMatcher.match(query: trimmed, candidate: note.name) != nil
            let snippet = cleanSnippet(note.listPreview(matching: trimmed))
            let item = PaletteItem(
              id: "note.\(note.id.uuidString)",
              title: note.name,
              subtitle: snippet,
              detail: note.collectionID.map { w.catalog.label($0) },
              icon: note.pinned ? "pin" : "doc.text",
              kind: isTitleMatch ? .item : .contentMatch,
              action: .execute { [w, onOpenNote] in
                w.reveal(note)
                w.searchMatchVisit = Library.SearchMatchVisit(record: note.id, query: trimmed)
                onOpenNote?(note.id)
              }
            )
            if isTitleMatch {
              titleNoteItems.append(item)
            } else {
              contentItems.append(item)
              if contentItems.count >= 12 { break }
            }
          }
        }
      }

      // Whiteboard card content matches
      var whiteboardContent: [PaletteItem] = []
      for note in w.items where !note.trashed && note.revision > 0 {
        guard let cards = note.board, !cards.isEmpty else { continue }
        if let matchedCard = cards.values.first(where: { $0.text.localizedStandardContains(trimmed) }) {
          whiteboardContent.append(
            PaletteItem(
              id: "board.\(note.id.uuidString)",
              title: note.name,
              subtitle: cleanSnippet(matchedCard.text),
              detail: note.collectionID.map { w.catalog.label($0) },
              icon: "rectangle.on.rectangle.angled",
              kind: .contentMatch,
              action: .execute { [w, onOpenNote] in
                w.reveal(note)
                w.openBoard(note)
                onOpenNote?(note.id)
              }
            )
          )
        }
      }

      var result: [PaletteSection] = []
      if !titleNoteItems.isEmpty {
        result.append(PaletteSection(id: "notes", title: "Notes", items: titleNoteItems))
      }
      if !contentItems.isEmpty {
        result.append(PaletteSection(id: "content", title: "Content matches", items: contentItems))
      }
      if !whiteboardContent.isEmpty {
        result.append(PaletteSection(id: "whiteboards", title: "Whiteboards", items: whiteboardContent))
      }
      return result
    }

    func showAllAction(for query: String) -> (() -> Void)? {
      let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return nil }
      return { [w] in
        w.browse(.all, criteria: SearchFilter(text: trimmed))
      }
    }
  }
#endif

// MARK: - Tasks Providers

#if TASKS
  @MainActor
  struct TasksCommandProvider: CommandProvider {
    let w: TaskList
    var onOpenTask: ((UUID) -> Void)? = nil
    var onFocusCapture: (() -> Void)? = nil

    private var targetRows: [Todo] {
      if w.selecting {
        return w.visible.filter { w.selection.contains($0.id) && !$0.trashed }
      }
      if let row = w.item(w.selected ?? w.highlighted), !row.trashed {
        return [row]
      }
      return []
    }

    func sections(for query: String) -> [PaletteSection] {
      let rows = targetRows
      let one = rows.first
      var actions: [PaletteItem] = []

      if paletteMatches(query, "New habit", "Create habit") {
        actions.append(PaletteItem(id: "tasks.newHabit", title: "New habit", icon: "repeat.circle",
          kind: .action, keywords: ["Create habit"], action: .execute { [w] in w.openComposer(habit: true) }))
      }
      if paletteMatches(query, "New task", "Create task", "Add task") {
        actions.append(
          PaletteItem(
            id: "tasks.new",
            title: "New task",
            icon: "plus.circle",
            shortcut: "⌘N",
            kind: .action,
            keywords: ["Create task", "Add task"],
            action: .execute { [w] in
              w.openComposer(habit: false)
            }
          )
        )
      }

      if paletteMatches(query, "New project", "Create project") {
        actions.append(
          PaletteItem(
            id: "tasks.newProject",
            title: "New project",
            icon: "folder.badge.plus",
            kind: .action,
            keywords: ["Create project"],
            action: .drillIn(
              .prompt(title: "New project", placeholder: "Project name…", submitLabel: "Create") {
                [w] name in
                let record = CollectionRecord(kind: .project, name: name)
                if w.saveGroup(record) {
                  w.browse(group: record.id)
                }
              }
            )
          )
        )
      }

      let hasActiveFocus = w.activeFocusTask != nil
      let focusTitle = hasActiveFocus ? "Open focus session" : "Start focus"
      if paletteMatches(query, focusTitle, "Start focus", "Focus", "Stop focus", "Timer") {
        actions.append(
          PaletteItem(
            id: "tasks.focus",
            title: focusTitle,
            icon: "timer",
            kind: .action,
            keywords: ["Focus", "Timer"],
            action: .execute { [w] in w.show(.focus) }
          )
        )
      }

      if !rows.isEmpty {
        if let one, rows.count == 1 {
          if one.revision > 0 && !one.trashed
            && paletteMatches(query, "View connections", "Connections", "Graph", "Dependencies")
          {
            actions.append(
              PaletteItem(
                id: "tasks.connections.graph",
                title: "View connections",
                icon: "arrow.triangle.branch",
                kind: .action,
                keywords: ["Connections", "Graph", "Dependencies"],
                isContextual: true,
                action: .execute { [w] in w.showGraph(one.id) }
              )
            )
          }
          if paletteMatches(query, "Blocked by", "Dependency", "Relationship", "Add connection") {
            actions.append(
              PaletteItem(
                id: "tasks.relationship.blockedBy", title: "Blocked by…", icon: "hand.raised", kind: .action,
                keywords: ["Blocked by", "Dependency", "Relationship", "Connection"],
                isContextual: true,
                action: .execute { [w] in w.present(.require, [one]) }
              )
            )
          }
          if paletteMatches(query, "Blocks", "Blocking", "Dependency", "Relationship") {
            actions.append(
              PaletteItem(
                id: "tasks.relationship.blocks", title: "Blocks…", icon: "exclamationmark.octagon", kind: .action,
                keywords: ["Blocks", "Blocking", "Dependency", "Relationship"],
                isContextual: true,
                action: .execute { [w] in w.present(.blocks, [one]) }
              )
            )
          }
          if paletteMatches(query, "Related to", "Relationship", "Add connection") {
            actions.append(
              PaletteItem(
                id: "tasks.relationship.related", title: "Related to…", icon: "link", kind: .action,
                keywords: ["Related to", "Relationship", "Connection"],
                isContextual: true,
                action: .execute { [w] in w.present(.related, [one]) }
              )
            )
          }
          if paletteMatches(query, "Parent task", "Subtask of", "Relationship") {
            actions.append(
              PaletteItem(
                id: "tasks.relationship.parent", title: "Parent task…", icon: "arrow.up.to.line", kind: .action,
                keywords: ["Parent task", "Subtask of", "Relationship"],
                isContextual: true,
                action: .execute { [w] in w.present(.parent, [one]) }
              )
            )
          }
          let isDone = one.completed != nil || one.canceled != nil
          let toggleTitle = isDone ? "Reopen task" : "Complete task"
          if paletteMatches(query, toggleTitle, "Complete", "Done", "Reopen") {
            actions.append(
              PaletteItem(
                id: "tasks.complete",
                title: toggleTitle,
                icon: isDone ? "arrow.uturn.backward.circle" : "checkmark.circle",
                kind: .action,
                keywords: ["Complete", "Done", "Reopen"],
                isContextual: true,
                action: .execute { [w] in w.toggle(one) }
              )
            )
          }
        }

        if paletteMatches(query, "Reschedule", "Plan for", "Schedule", "Date") {
          actions.append(
            PaletteItem(
              id: "tasks.reschedule",
              title: "Reschedule",
              icon: "calendar",
              kind: .action,
              keywords: ["Plan for", "Schedule", "Date"],
              isContextual: true,
              action: .drillIn(
                .list(title: "Reschedule…", placeholder: "Choose a day…") { [w] dateQuery in
                  let cal = Calendar.current
                  let today = cal.startOfDay(for: Date())
                  let tomorrow = cal.date(byAdding: .day, value: 1, to: today) ?? today
                  let nextWeek = cal.date(byAdding: .day, value: 7, to: today) ?? today
                  let presets: [(String, String, Date?)] = [
                    ("Today", "sun.max", today),
                    ("Tomorrow", "sunrise", tomorrow),
                    ("Next week", "calendar.badge.plus", nextWeek),
                    ("Clear planned date", "xmark.circle", nil),
                  ]
                  let items = presets.compactMap { title, icon, targetDate -> PaletteItem? in
                    guard paletteMatches(dateQuery, title) else { return nil }
                    return PaletteItem(
                      id: "tasks.reschedule.\(title)",
                      title: title,
                      detail: targetDate?.formatted(.dateTime.weekday(.abbreviated).month().day()),
                      icon: icon,
                      kind: .item,
                      action: .execute {
                        _ = w.change(rows, "schedule", targetDate.map { .date($0) })
                      }
                    )
                  }
                  return [PaletteSection(id: "dates", title: "", items: items)]
                }
              )
            )
          )
        }

        if paletteMatches(query, "Prioritize", "Priority", "High", "Medium", "Low") {
          actions.append(
            PaletteItem(
              id: "tasks.priority",
              title: "Prioritize",
              icon: "flag",
              kind: .action,
              keywords: ["Priority", "High", "Medium", "Low"],
              isContextual: true,
              action: .drillIn(
                .list(title: "Set priority…", placeholder: "Choose priority…") { [w] priQuery in
                  let levels: [(String, Int?, String)] = [
                    ("High", 3, "flag.fill"),
                    ("Medium", 2, "flag"),
                    ("Low", 1, "flag"),
                    ("None", nil, "minus.circle"),
                  ]
                  let items = levels.compactMap { title, level, icon -> PaletteItem? in
                    guard paletteMatches(priQuery, title) else { return nil }
                    return PaletteItem(
                      id: "tasks.priority.\(title)",
                      title: title,
                      icon: icon,
                      kind: .item,
                      action: .execute {
                        _ = w.change(rows, "priority", level.map { .number($0) })
                      }
                    )
                  }
                  return [PaletteSection(id: "priority", title: "", items: items)]
                }
              )
            )
          )
        }

        if paletteMatches(query, "Change status", "Status", "Stage") {
          actions.append(
            PaletteItem(
              id: "tasks.status",
              title: "Change status",
              icon: "circle.lefthalf.filled",
              kind: .action,
              keywords: ["Status", "Stage"],
              isContextual: true,
              action: .drillIn(
                .list(title: "Change status…", placeholder: "Find status…") { [w] stageQuery in
                  let stages = w.availableStages(for: rows)
                  let items = stages.filter { paletteMatches(stageQuery, $0.name) }.map { stage in
                    PaletteItem(
                      id: "tasks.stage.\(stage.id)",
                      title: stage.name,
                      icon: stage.symbol,
                      kind: .item,
                      action: .execute { _ = w.change(rows, "stage", .stage(stage)) }
                    )
                  }
                  return [PaletteSection(id: "stages", title: "", items: items)]
                }
              )
            )
          )
        }

        if paletteMatches(query, "Move to project", "Change project", "Move task", "Project") {
          actions.append(
            PaletteItem(
              id: "tasks.move",
              title: "Move to project",
              icon: "folder",
              kind: .action,
              keywords: ["Change project", "Move task", "Project"],
              isContextual: true,
              action: .drillIn(
                .list(title: "Move task to…", placeholder: "Find project…") { [w] projQuery in
                  var items: [PaletteItem] = []
                  if paletteMatches(projQuery, "Inbox") {
                    items.append(
                      PaletteItem(
                        id: "tasks.move.inbox",
                        title: "Inbox",
                        icon: "tray",
                        kind: .item,
                        action: .execute { _ = w.change(rows, "project") }
                      )
                    )
                  }
                  for project in w.catalog.groups(.project)
                  where paletteMatches(projQuery, project.name) {
                    items.append(
                      PaletteItem(
                        id: "tasks.move.\(project.id)",
                        title: project.name,
                        icon: "folder",
                        kind: .item,
                        action: .execute { _ = w.change(rows, "project", .project(project.id)) }
                      )
                    )
                  }
                  return [PaletteSection(id: "projects", title: "", items: items)]
                }
              )
            )
          )
        }

        if paletteMatches(query, "Labels", "Tags", "Add label") {
          actions.append(
            PaletteItem(
              id: "tasks.labels",
              title: "Labels",
              icon: "tag",
              kind: .action,
              keywords: ["Tags", "Add label"],
              isContextual: true,
              action: .drillIn(
                .list(title: "Toggle label…", placeholder: "Find label…") { [w] tagQuery in
                  let items = w.catalog.groups(.tag)
                    .filter { paletteMatches(tagQuery, $0.name) }
                    .map { tag in
                      let applied = rows.allSatisfy { $0.tagIDs?.contains(tag.id) == true }
                      return PaletteItem(
                        id: "tasks.tag.\(tag.id)",
                        title: tag.name,
                        detail: applied ? "Remove" : "Add",
                        icon: applied ? "checkmark.circle.fill" : "tag",
                        kind: .item,
                        action: .execute {
                          _ = w.organize(rows, applied ? "untag" : "tag", name: tag.id)
                        }
                      )
                    }
                  return [PaletteSection(id: "labels", title: "", items: items)]
                }
              )
            )
          )
        }

        if let one, rows.count == 1 {
          if paletteMatches(query, "Add subtask", "Subtask") {
            actions.append(
              PaletteItem(
                id: "tasks.subtask",
                title: "Add subtask",
                icon: "plus.square.on.square",
                kind: .action,
                keywords: ["Subtask"],
                isContextual: true,
                action: .drillIn(
                  .prompt(title: "Add subtask", placeholder: "Subtask name…", submitLabel: "Add") {
                    [w] title in
                    _ = w.createRelatedTask(title: title, from: one, kind: .subtask)
                  }
                )
              )
            )
          }
          if paletteMatches(query, "Rename task", "Rename") {
            actions.append(
              PaletteItem(
                id: "tasks.rename",
                title: "Rename task",
                icon: "pencil",
                kind: .action,
                keywords: ["Rename"],
                isContextual: true,
                action: .drillIn(
                  .prompt(
                    title: "Rename task",
                    placeholder: "Task title…",
                    submitLabel: "Save",
                    initialValue: one.title
                  ) { [w] title in
                    if var updated = w.item(one.id) {
                      updated.title = title
                      w.save(updated)
                    }
                  }
                )
              )
            )
          }
        }

        if paletteMatches(query, "Move task to Trash", "Move to Trash", "Delete task", "Trash") {
          actions.append(
            PaletteItem(
              id: "tasks.trash",
              title: rows.count == 1 ? "Move task to Trash" : "Move \(rows.count) tasks to Trash",
              icon: "trash",
              isDestructive: true,
              kind: .action,
              keywords: ["Move to Trash", "Delete task", "Trash"],
              isContextual: true,
              action: .execute { [w] in
                if rows.count == 1, let one { w.trash(one) } else { _ = w.organize(rows, "trash") }
              }
            )
          )
        }
      }

      var navigation: [PaletteItem] = []

      let destinations: [(String, Scope, String)] = [
        ("Go to inbox", .inbox, "tray"),
        ("Go to today", .today, "sun.max"),
        ("Go to upcoming", .upcoming, "calendar"),
        ("Go to all tasks", .all, "square.stack"),
        ("Go to habits", .habits, "repeat.circle"),
        ("Go to history", .done, "book.closed"),
        ("Go to Trash", .trash, "trash"),
      ]
      for (title, scope, icon) in destinations where paletteMatches(query, title, scope.rawValue) {
        navigation.append(
          PaletteItem(
            id: "tasks.nav.\(scope.rawValue)",
            title: title,
            icon: icon,
            kind: .navigation,
            keywords: [scope.rawValue],
            action: .execute { [w] in
              w.browse(scope)
            }
          )
        )
      }

      if paletteMatches(query, "Open review", "Review", "Statistics") {
        navigation.append(
          PaletteItem(
            id: "tasks.nav.review",
            title: "Open review",
            icon: "chart.bar",
            kind: .navigation,
            keywords: ["Review", "Statistics"],
            action: .execute { [w] in w.show(.review) }
          )
        )
      }

      let layouts: [(String, TaskLayout, String)] = [
        ("Switch to List view", .list, "list.bullet"),
        ("Switch to Board view", .board, "rectangle.split.3x1"),
        ("Switch to Timeline view", .timeline, "calendar.day.timeline.left"),
        ("Switch to Matrix view", .matrix, "square.grid.2x2"),
      ]
      for (title, layout, icon) in layouts
      where !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && paletteMatches(query, title)
      {
        navigation.append(
          PaletteItem(
            id: "tasks.layout.\(title)",
            title: title,
            icon: icon,
            kind: .navigation,
            action: .execute { [w] in w.layout = layout }
          )
        )
      }

      if paletteMatches(query, "Open settings", "Preferences", "Settings") {
        navigation.append(
          PaletteItem(
            id: "tasks.nav.settings",
            title: "Open settings",
            icon: "gearshape",
            shortcut: "⌘,",
            kind: .navigation,
            keywords: ["Preferences", "Settings"],
            action: .execute { [w] in openAppSettings(w) }
          )
        )
      }

      let savedFilters = w.catalog.groups(.search)
      var filterCommands: [PaletteItem] = []

      for saved in savedFilters {
        let summary = w.filterSummary(saved.filter)
        guard let destination = w.destinationTitle(saved) else { continue }
        let title = destination + " / " + saved.name
        if paletteMatches(query, title, "View", "Saved view", summary) {
          filterCommands.append(
            PaletteItem(
              id: "tasks.filter.apply.\(saved.id)",
              title: title,
              subtitle: summary.isEmpty ? nil : summary,
              detail: w.selectedViewID == saved.id ? "Active" : nil,
              icon: "line.3.horizontal.decrease.circle",
              kind: .action,
              keywords: [saved.name, "Filter", "Saved filter"],
              action: .execute { [w] in
                w.openSavedView(saved)
              }
            )
          )
        }
      }

      if w.canSaveView && paletteMatches(query, "Save view", "Save current view", "Filter") {
        filterCommands.append(
          PaletteItem(
            id: "tasks.filter.save",
            title: "Save current view…",
            icon: "bookmark",
            kind: .action,
            keywords: ["Save view", "Filter"],
            action: .drillIn(
              .prompt(title: "Save view", placeholder: "View name…", submitLabel: "Save") {
                [w] name in
                _ = w.saveView(named: name)
              }
            )
          )
        )
      }

      if w.hasActiveFilter && paletteMatches(query, "Clear filters", "Reset filters", "Filter") {
        filterCommands.append(
          PaletteItem(
            id: "tasks.filter.clear",
            title: "Clear filters",
            icon: "xmark.circle",
            kind: .action,
            keywords: ["Reset filters", "Filter"],
            action: .execute { [w] in w.clearFilterCriteria() }
          )
        )
      }

      var result: [PaletteSection] = []
      if !actions.isEmpty { result.append(PaletteSection(id: "actions", title: "Actions", items: actions)) }
      if !filterCommands.isEmpty { result.append(PaletteSection(id: "filters", title: "Filters", items: filterCommands)) }
      if !navigation.isEmpty { result.append(PaletteSection(id: "navigation", title: "Navigation", items: navigation)) }
      return result
    }
  }

  @MainActor
  struct TasksSearchProvider: SearchProvider {
    let w: TaskList
    var onOpenTask: ((UUID) -> Void)? = nil

    var placeholder: String { "Search tasks…" }

    private func taskDetail(_ task: Todo) -> String {
      let prefix = w.catalog.identifier(for: task).map { $0 + " · " } ?? ""
      if let parentRaw = task.parentID, let parentUUID = UUID(uuidString: parentRaw),
        let parent = w.item(parentUUID), !parent.trashed
      {
        return prefix + "Subtask · \(parent.name)"
      }
      return prefix + (task.collectionID.map { w.catalog.label($0) } ?? "Inbox")
    }

    func sections(for query: String) -> [PaletteSection] {
      let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.isEmpty {
        let recent = w.recentItems.map { task in
          PaletteItem(
            id: "recent.\(task.id.uuidString)",
            title: task.name,
            detail: taskDetail(task),
            icon: task.completed != nil ? "checkmark.circle.fill" : "circle",
            kind: .item,
            action: .execute { [w, onOpenTask] in
              w.jump(task)
              onOpenTask?(task.id)
            },
            splitAction: { [w] in
              w.openInSplit { dest in
                dest.highlighted = nil
                dest.selected = task.id
              }
            }
          )
        }
        return recent.isEmpty ? [] : [PaletteSection(id: "recent", title: "Recent", items: recent)]
      }

      let filterItems = w.catalog.groups(.search).compactMap { saved -> PaletteItem? in
        guard let destination = w.destinationTitle(saved) else { return nil }
        let title = destination + " / " + saved.name
        let summary = w.filterSummary(saved.filter)
        guard paletteMatches(trimmed, title, summary) else { return nil }
        return PaletteItem(
          id: "filter.\(saved.id)", title: title,
          subtitle: summary.isEmpty ? nil : summary,
          icon: "bookmark", kind: .item,
          action: .execute { [w] in w.openSavedView(saved) }
        )
      }

      // 2. Projects
      let projectItems = w.catalog.groups(.project)
        .filter { paletteMatches(trimmed, $0.name) }
        .map { project in
          PaletteItem(
            id: "project.\(project.id)",
            title: project.name,
            icon: "folder",
            kind: .item,
            action: .execute { [w] in
              w.browse(group: project.id)
            }
          )
        }

      // 3. Instant quick lookup: task & subtask titles
      var taskItems: [PaletteItem] = []
      for task in w.items where !task.trashed {
        if PaletteMatcher.match(query: trimmed, candidate: task.name) != nil
          || w.catalog.taskIdentifiers(for: task).contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
          taskItems.append(
            PaletteItem(
              id: "task.\(task.id.uuidString)",
              title: task.name,
              detail: taskDetail(task),
              icon: task.completed != nil ? "checkmark.circle.fill" : "circle",
              kind: .item,
              action: .execute { [w, onOpenTask] in
                w.jump(task)
                w.searchMatchVisit = Library.SearchMatchVisit(record: task.id, query: trimmed)
                onOpenTask?(task.id)
              },
              splitAction: { [w] in
                w.openInSplit { dest in
                  dest.highlighted = nil
                  dest.selected = task.id
                  dest.searchMatchVisit = Library.SearchMatchVisit(record: task.id, query: trimmed)
                }
              }
            )
          )
          if taskItems.count >= 12 { break }
        }
      }

      // 4. Labels
      let habitItems = w.catalog.groups(.habit)
        .filter { paletteMatches(trimmed, $0.name, $0.habit?.details ?? "") }
        .map { record in
          PaletteItem(id: "habit." + record.id, title: record.name, icon: "repeat.circle", kind: .item,
            action: .execute { [w] in
              w.openHabit(record)
            })
        }

      let labelItems = w.catalog.groups(.tag)
        .filter { paletteMatches(trimmed, $0.name) }
        .map { tag in
          PaletteItem(
            id: "label.\(tag.id)",
            title: tag.name,
            icon: "tag",
            kind: .item,
            action: .execute { [w] in
              w.browse(.all, criteria: SearchFilter(tag: tag.id))
            }
          )
        }

      var result: [PaletteSection] = []
      if !filterItems.isEmpty { result.append(PaletteSection(id: "filters", title: "Views", items: filterItems)) }
      if !projectItems.isEmpty { result.append(PaletteSection(id: "projects", title: "Projects", items: projectItems)) }
      if !taskItems.isEmpty { result.append(PaletteSection(id: "tasks", title: "Tasks", items: taskItems)) }
      if !habitItems.isEmpty { result.append(PaletteSection(id: "habits", title: "Habits", items: habitItems)) }
      if !labelItems.isEmpty { result.append(PaletteSection(id: "labels", title: "Labels", items: labelItems)) }
      return result
    }

    func asyncSections(for query: String) async -> [PaletteSection] {
      let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return [] }

      let hits = await w.paletteSearchAsync(trimmed, limit: 25)
      guard !Task.isCancelled else { return [] }

      var seenIDs = Set<UUID>()
      var titleTaskItems: [PaletteItem] = []
      var contentItems: [PaletteItem] = []

      for hit in hits {
        guard let task = w.item(hit.id), !task.trashed, seenIDs.insert(task.id).inserted else {
          continue
        }
        let bodySnippet = cleanSnippet(hit.snippet)
          ?? (task.body.localizedStandardContains(trimmed)
            ? cleanSnippet(String(task.body.passage(matching: trimmed).prefix(140)))
            : nil)
        let isTitleMatch = PaletteMatcher.match(query: trimmed, candidate: task.name) != nil
        let item = PaletteItem(
          id: "task.\(task.id.uuidString)",
          title: task.name,
          subtitle: bodySnippet,
          detail: taskDetail(task),
          icon: task.completed != nil ? "checkmark.circle.fill" : "circle",
          kind: isTitleMatch ? .item : .contentMatch,
          action: .execute { [w, onOpenTask] in
            w.jump(task)
            w.searchMatchVisit = Library.SearchMatchVisit(record: task.id, query: trimmed)
            onOpenTask?(task.id)
          }
        )
        if isTitleMatch {
          titleTaskItems.append(item)
        } else {
          contentItems.append(item)
        }
      }

      // Unsaved/local fallback for descriptions
      if contentItems.count < 12 {
        for task in w.items where !task.trashed && !seenIDs.contains(task.id) {
          if task.body.localizedStandardContains(trimmed) {
            seenIDs.insert(task.id)
            let bodySnippet = cleanSnippet(String(task.body.passage(matching: trimmed).prefix(140)))
            let isTitleMatch = PaletteMatcher.match(query: trimmed, candidate: task.name) != nil
            let item = PaletteItem(
              id: "task.\(task.id.uuidString)",
              title: task.name,
              subtitle: bodySnippet,
              detail: taskDetail(task),
              icon: task.completed != nil ? "checkmark.circle.fill" : "circle",
              kind: isTitleMatch ? .item : .contentMatch,
              action: .execute { [w, onOpenTask] in
                w.jump(task)
                w.searchMatchVisit = Library.SearchMatchVisit(record: task.id, query: trimmed)
                onOpenTask?(task.id)
              },
              splitAction: { [w] in
                w.openInSplit { dest in
                  dest.highlighted = nil
                  dest.selected = task.id
                  dest.searchMatchVisit = Library.SearchMatchVisit(record: task.id, query: trimmed)
                }
              }
            )
            if isTitleMatch {
              titleTaskItems.append(item)
            } else {
              contentItems.append(item)
              if contentItems.count >= 12 { break }
            }
          }
        }
      }

      var result: [PaletteSection] = []
      if !titleTaskItems.isEmpty {
        result.append(PaletteSection(id: "tasks", title: "Tasks", items: titleTaskItems))
      }
      if !contentItems.isEmpty {
        result.append(PaletteSection(id: "content", title: "Content matches", items: contentItems))
      }
      return result
    }

    func showAllAction(for query: String) -> (() -> Void)? {
      let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return nil }
      return { [w] in
        w.browse(.all, criteria: SearchFilter(text: trimmed))
        w.displaySearchResults()
      }
    }
  }
#endif

// MARK: - Journal Providers

#if JOURNAL
  @MainActor
  struct JournalCommandProvider: CommandProvider {
    let w: Diary
    var onOpenEntry: ((UUID) -> Void)? = nil
    var onSelectMode: ((JournalViewMode) -> Void)? = nil

    func sections(for query: String) -> [PaletteSection] {
      let currentEntry = w.item(w.selected).flatMap { $0.trashed ? nil : $0 }
      var actions: [PaletteItem] = []

      if paletteMatches(query, "New entry today", "New entry", "Create entry") {
        actions.append(
          PaletteItem(
            id: "journal.new",
            title: "New entry today",
            icon: "square.and.pencil",
            shortcut: "⌘N",
            kind: .action,
            keywords: ["New entry", "Create entry"],
            action: .execute { [w, onOpenEntry] in
              w.create(today: true)
              if let id = w.selected { onOpenEntry?(id) }
            }
          )
        )
      }

      if paletteMatches(query, "Jump to date", "Go to date", "Date") {
        actions.append(
          PaletteItem(
            id: "journal.jumpDate",
            title: "Jump to date",
            icon: "calendar.badge.clock",
            kind: .action,
            keywords: ["Go to date", "Date"],
            action: .drillIn(
              .list(title: "Jump to date…", placeholder: "Today, Yesterday, or YYYY-MM-DD…") {
                [w, onSelectMode] dateQuery in
                let cal = Calendar.current
                let now = Date()
                var items: [PaletteItem] = []

                let trimmedDate = dateQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                if let parsed = parseJournalDate(trimmedDate) {
                  let label = parsed.formatted(date: .long, time: .omitted)
                  items.append(
                    PaletteItem(
                      id: "journal.date.parsed",
                      title: label,
                      detail: "Jump to date",
                      icon: "calendar",
                      kind: .item,
                      action: .execute {
                        w.day = parsed
                        w.scope = .all
                        w.viewMode = .calendar
                        onSelectMode?(.calendar)
                      }
                    )
                  )
                }

                let presets: [(String, Date)] = [
                  ("Today", now),
                  ("Yesterday", cal.date(byAdding: .day, value: -1, to: now) ?? now),
                  ("One week ago", cal.date(byAdding: .day, value: -7, to: now) ?? now),
                  ("One month ago", cal.date(byAdding: .month, value: -1, to: now) ?? now),
                  ("One year ago", cal.date(byAdding: .year, value: -1, to: now) ?? now),
                ]
                for (label, targetDate) in presets where paletteMatches(dateQuery, label) {
                  items.append(
                    PaletteItem(
                      id: "journal.date.\(label)",
                      title: label,
                      detail: targetDate.formatted(date: .abbreviated, time: .omitted),
                      icon: "calendar",
                      kind: .item,
                      action: .execute {
                        w.day = targetDate
                        w.scope = .all
                        w.viewMode = .calendar
                        onSelectMode?(.calendar)
                      }
                    )
                  )
                }
                return [PaletteSection(id: "dates", title: "", items: items)]
              }
            )
          )
        )
      }

      if paletteMatches(query, "New journal", "Create journal") {
        actions.append(
          PaletteItem(
            id: "journal.newJournal",
            title: "New journal",
            icon: "book.closed",
            kind: .action,
            keywords: ["Create journal"],
            action: .drillIn(
              .prompt(title: "New journal", placeholder: "Journal name…", submitLabel: "Create") {
                [w] name in
                let record = CollectionRecord(kind: .journal, name: name)
                if w.saveGroup(record) {
                  w.selectJournal(record.id)
                }
              }
            )
          )
        )
      }

      if let entry = currentEntry {
        if paletteMatches(query, "Move entry to journal", "Move to journal", "Move entry") {
          actions.append(
            PaletteItem(
              id: "journal.move",
              title: "Move entry to journal",
              icon: "folder",
              kind: .action,
              keywords: ["Move to journal", "Move entry"],
              isContextual: true,
              action: .drillIn(
                .list(title: "Move entry to…", placeholder: "Find journal…") { [w] jQuery in
                  var items: [PaletteItem] = []
                  if paletteMatches(jQuery, "No journal", "Unfiled") {
                    items.append(
                      PaletteItem(
                        id: "journal.move.none",
                        title: "No journal",
                        icon: "tray",
                        kind: .item,
                        action: .execute { w.moveEntry(entry, to: nil) }
                      )
                    )
                  }
                  for journal in w.catalog.groups(.journal) where paletteMatches(jQuery, journal.name) {
                    items.append(
                      PaletteItem(
                        id: "journal.move.\(journal.id)",
                        title: journal.name,
                        icon: "book.closed",
                        kind: .item,
                        action: .execute { w.moveEntry(entry, to: journal.id) }
                      )
                    )
                  }
                  return [PaletteSection(id: "journals", title: "", items: items)]
                }
              )
            )
          )
        }

        let favTitle = entry.favorite == true ? "Remove from favorites" : "Favorite entry"
        if paletteMatches(query, favTitle, "Favorite", "Star") {
          actions.append(
            PaletteItem(
              id: "journal.favorite",
              title: favTitle,
              icon: entry.favorite == true ? "star.slash" : "star",
              kind: .action,
              keywords: ["Favorite", "Star"],
              isContextual: true,
              action: .execute { [w] in
                let next = !(entry.favorite == true)
                w.binding(entry, \.favorite).wrappedValue = next
              }
            )
          )
        }

        if paletteMatches(query, "Move entry to Trash", "Move to Trash", "Delete entry", "Trash") {
          actions.append(
            PaletteItem(
              id: "journal.trash",
              title: "Move entry to Trash",
              icon: "trash",
              isDestructive: true,
              kind: .action,
              keywords: ["Move to Trash", "Delete entry", "Trash"],
              isContextual: true,
              action: .execute { [w] in w.trash(entry) }
            )
          )
        }
      }

      var navigation: [PaletteItem] = []

      for mode in JournalViewMode.allCases where paletteMatches(query, "Go to " + mode.rawValue, mode.rawValue) {
        navigation.append(
          PaletteItem(
            id: "journal.mode.\(mode.rawValue)",
            title: "Go to " + mode.rawValue.lowercased(),
            icon: mode.icon,
            kind: .navigation,
            keywords: [mode.rawValue],
            action: .execute { [w, onSelectMode] in
              w.chooseMode(mode)
              onSelectMode?(mode)
            }
          )
        )
      }

      if paletteMatches(query, "Go to all journals", "All journals") {
        navigation.append(
          PaletteItem(
            id: "journal.nav.all",
            title: "Go to all journals",
            icon: "books.vertical",
            kind: .navigation,
            keywords: ["All journals"],
            action: .execute { [w, onSelectMode] in
              w.selectJournal(nil)
              onSelectMode?(w.viewMode)
            }
          )
        )
      }

      if paletteMatches(query, "Go to Trash", "Trash", "Recently deleted") {
        navigation.append(
          PaletteItem(
            id: "journal.nav.trash",
            title: "Go to Trash",
            icon: "trash",
            kind: .navigation,
            keywords: ["Trash", "Recently deleted"],
            action: .execute { [w] in w.browse(.trash) }
          )
        )
      }

      if Privacy.shared.enabled && paletteMatches(query, "Lock journal", "Lock") {
        navigation.append(
          PaletteItem(
            id: "journal.nav.lock",
            title: "Lock journal",
            icon: "lock",
            kind: .action,
            keywords: ["Lock"],
            action: .execute { Privacy.shared.lock() }
          )
        )
      }

      if paletteMatches(query, "Open settings", "Preferences", "Settings") {
        navigation.append(
          PaletteItem(
            id: "journal.nav.settings",
            title: "Open settings",
            icon: "gearshape",
            shortcut: "⌘,",
            kind: .navigation,
            keywords: ["Preferences", "Settings"],
            action: .execute { [w] in openAppSettings(w) }
          )
        )
      }

      var result: [PaletteSection] = []
      if !actions.isEmpty { result.append(PaletteSection(id: "actions", title: "Actions", items: actions)) }
      if !navigation.isEmpty { result.append(PaletteSection(id: "navigation", title: "Navigation", items: navigation)) }
      return result
    }

    private func parseJournalDate(_ raw: String) -> Date? {
      guard !raw.isEmpty else { return nil }
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      for format in ["yyyy-MM-dd", "yyyy/MM/dd", "yyyy.MM.dd", "MMM d, yyyy", "MMMM d, yyyy", "M/d/yyyy"] {
        formatter.dateFormat = format
        if let date = formatter.date(from: raw) { return date }
      }
      if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) {
        let range = NSRange(location: 0, length: (raw as NSString).length)
        if let match = detector.firstMatch(in: raw, options: [], range: range) {
          return match.date
        }
      }
      return nil
    }
  }

  @MainActor
  struct JournalSearchProvider: SearchProvider {
    let w: Diary
    var onOpenEntry: ((UUID) -> Void)? = nil
    var onSelectMode: ((JournalViewMode) -> Void)? = nil

    var placeholder: String { "Search journal…" }

    private func entryDetail(_ entry: Entry) -> String {
      let dateLabel = entry.date.formatted(date: .abbreviated, time: .omitted)
      return entry.collectionID.map { "\(dateLabel) · \(w.catalog.label($0))" } ?? dateLabel
    }

    func sections(for query: String) -> [PaletteSection] {
      let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.isEmpty {
        let recent = w.recentItems.map { entry in
          PaletteItem(
            id: "recent.\(entry.id.uuidString)",
            title: entry.name,
            detail: entry.date.formatted(date: .abbreviated, time: .omitted),
            icon: "book.pages",
            kind: .item,
            action: .execute { [w, onOpenEntry] in
              w.openEntry(entry)
              onOpenEntry?(entry.id)
            }
          )
        }
        return recent.isEmpty ? [] : [PaletteSection(id: "recent", title: "Recent", items: recent)]
      }

      // 1. Instant quick lookup: entry titles & dates
      var entryItems: [PaletteItem] = []
      var dateItems: [PaletteItem] = []
      for entry in w.items where !entry.trashed {
        let fullDate = entry.date.formatted(date: .long, time: .omitted)
        let isoDate = entry.date.formatted(.iso8601.year().month().day())
        let matchesTitle = PaletteMatcher.match(query: trimmed, candidate: entry.name) != nil
        let matchesDate = fullDate.localizedStandardContains(trimmed)
          || isoDate.localizedStandardContains(trimmed)

        if matchesTitle {
          entryItems.append(
            PaletteItem(
              id: "entry.\(entry.id.uuidString)",
              title: entry.name,
              detail: entryDetail(entry),
              icon: "book.pages",
              kind: .item,
              identifiers: [isoDate, fullDate],
              action: .execute { [w, onOpenEntry] in
                w.openEntry(entry)
                w.searchMatchVisit = Library.SearchMatchVisit(record: entry.id, query: trimmed)
                onOpenEntry?(entry.id)
              }
            )
          )
        } else if matchesDate {
          dateItems.append(
            PaletteItem(
              id: "entry.\(entry.id.uuidString)",
              title: entry.name,
              detail: entry.date.formatted(date: .abbreviated, time: .omitted),
              icon: "calendar",
              kind: .item,
              identifiers: [isoDate, fullDate],
              action: .execute { [w, onOpenEntry] in
                w.openEntry(entry)
                onOpenEntry?(entry.id)
              }
            )
          )
        }
        if entryItems.count >= 12 && dateItems.count >= 8 { break }
      }

      // 2. Journals
      let journalItems = w.catalog.groups(.journal)
        .filter { paletteMatches(trimmed, $0.name) }
        .map { journal in
          PaletteItem(
            id: "journal.\(journal.id)",
            title: journal.name,
            icon: "book.closed",
            kind: .item,
            action: .execute { [w, onSelectMode] in
              w.selectJournal(journal.id)
              onSelectMode?(w.viewMode)
            }
          )
        }

      var result: [PaletteSection] = []
      if !entryItems.isEmpty { result.append(PaletteSection(id: "entries", title: "Entries", items: entryItems)) }
      if !dateItems.isEmpty { result.append(PaletteSection(id: "dates", title: "Dates", items: dateItems)) }
      if !journalItems.isEmpty { result.append(PaletteSection(id: "journals", title: "Journals", items: journalItems)) }
      return result
    }

    func asyncSections(for query: String) async -> [PaletteSection] {
      let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return [] }

      let hits = await w.paletteSearchAsync(trimmed, limit: 25)
      guard !Task.isCancelled else { return [] }

      var seenIDs = Set<UUID>()
      var titleEntryItems: [PaletteItem] = []
      var contentItems: [PaletteItem] = []

      for hit in hits {
        guard let entry = w.item(hit.id), !entry.trashed, seenIDs.insert(entry.id).inserted else {
          continue
        }
        let snippet = cleanSnippet(hit.snippet)
          ?? (entry.body.localizedStandardContains(trimmed)
            ? cleanSnippet(String(entry.body.passage(matching: trimmed).prefix(140)))
            : nil)
        let isTitleMatch = PaletteMatcher.match(query: trimmed, candidate: entry.name) != nil
        let isoDate = entry.date.formatted(.iso8601.year().month().day())
        let item = PaletteItem(
          id: "entry.\(entry.id.uuidString)",
          title: entry.name,
          subtitle: snippet,
          detail: entryDetail(entry),
          icon: "book.pages",
          kind: isTitleMatch ? .item : .contentMatch,
          identifiers: [isoDate],
          action: .execute { [w, onOpenEntry] in
            w.openEntry(entry)
            w.searchMatchVisit = Library.SearchMatchVisit(record: entry.id, query: trimmed)
            onOpenEntry?(entry.id)
          }
        )
        if isTitleMatch {
          titleEntryItems.append(item)
        } else {
          contentItems.append(item)
        }
      }

      // Unsaved/local fallback for entry bodies
      if contentItems.count < 12 {
        for entry in w.items where !entry.trashed && !seenIDs.contains(entry.id) {
          if entry.body.localizedStandardContains(trimmed) {
            seenIDs.insert(entry.id)
            let snippet = cleanSnippet(String(entry.body.passage(matching: trimmed).prefix(140)))
            let isTitleMatch = PaletteMatcher.match(query: trimmed, candidate: entry.name) != nil
            let item = PaletteItem(
              id: "entry.\(entry.id.uuidString)",
              title: entry.name,
              subtitle: snippet,
              detail: entryDetail(entry),
              icon: "book.pages",
              kind: isTitleMatch ? .item : .contentMatch,
              action: .execute { [w, onOpenEntry] in
                w.openEntry(entry)
                w.searchMatchVisit = Library.SearchMatchVisit(record: entry.id, query: trimmed)
                onOpenEntry?(entry.id)
              }
            )
            if isTitleMatch {
              titleEntryItems.append(item)
            } else {
              contentItems.append(item)
              if contentItems.count >= 12 { break }
            }
          }
        }
      }

      // Locations
      var locationItems: [PaletteItem] = []
      var seenPlaces = Set<String>()
      for entry in w.items where !entry.trashed {
        for place in entry.resolvedPlaces {
          let nameMatch = PaletteMatcher.match(query: trimmed, candidate: place.name) != nil
          let addrMatch = place.address?.localizedStandardContains(trimmed) == true
          if nameMatch || addrMatch {
            let key = "\(entry.id.uuidString)-\(place.name.lowercased())"
            guard seenPlaces.insert(key).inserted else { continue }
            locationItems.append(
              PaletteItem(
                id: "loc.\(key)",
                title: place.name,
                subtitle: entry.name,
                detail: entry.date.formatted(date: .abbreviated, time: .omitted),
                icon: "mappin.and.ellipse",
                kind: nameMatch ? .item : .contentMatch,
                action: .execute { [w, onOpenEntry] in
                  w.openEntry(entry)
                  onOpenEntry?(entry.id)
                }
              )
            )
            if locationItems.count >= 8 { break }
          }
        }
        if locationItems.count >= 8 { break }
      }

      var result: [PaletteSection] = []
      if !titleEntryItems.isEmpty {
        result.append(PaletteSection(id: "entries", title: "Entries", items: titleEntryItems))
      }
      if !contentItems.isEmpty {
        result.append(PaletteSection(id: "content", title: "Content matches", items: contentItems))
      }
      if !locationItems.isEmpty {
        result.append(PaletteSection(id: "locations", title: "Locations", items: locationItems))
      }
      return result
    }

    func showAllAction(for query: String) -> (() -> Void)? {
      let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return nil }
      return { [w, onSelectMode] in
        w.selectJournal(nil)
        w.viewMode = .timeline
        onSelectMode?(.timeline)
        w.filter = SearchFilter(text: trimmed)
      }
    }
  }
#endif
