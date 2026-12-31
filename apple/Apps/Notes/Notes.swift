import SwiftUI

struct Product: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage("NotesSidebarWidth") private var sidebarWidth = 194.0
  @Environment(\.openWindow) private var openWindow
  private typealias PaneState<Value> = SwiftUI.State<Value>
  @PaneState private var activePane: UUID?
  static let kind = Kind.notes
  @AppStorage("NotesLibraryVisible") private var libraryVisible = true
  @PaneState private var compactLibrary = false
  @PaneState private var creatingFolder = false
  @PaneState private var renamingFolderID: String?
  @PaneState private var deletingFolder: CollectionRecord?
  static let width: CGFloat = 1190
  @ObservedObject var w: AppModel

  private var containerTitle: String {
    if w.scope == .trash { return String(localized: "Trash") }
    if w.filter.starred { return "Pinned" }
    if let tag = w.tagFilter { return "#" + w.catalog.label(tag) }
    return w.group.isEmpty ? String(localized: "All Notes") : w.catalog.label(w.group)
  }

  @ViewBuilder private func noteMenu(_ row: Note) -> some View {
    let targets =
      (w.selecting && w.selection.contains(row.id))
      ? w.visible.filter { w.selection.contains($0.id) }
      : [row]
    if row.trashed {
      HaruButton("Restore", systemImage: "arrow.uturn.left") {
        if targets.count > 1 {
          w.organize(targets, "restore")
        } else {
          w.trash(row)
        }
      }
    } else {
      if targets.count == 1 {
        HaruButton(row.pinned ? "Unpin" : "Pin", systemImage: "pin") {
          w.binding(row, \.pinned).wrappedValue.toggle()
        }
      }
      HaruActionGroup("Move to Folder", systemImage: "folder") {
        HaruButton("Unfiled") { w.organize(targets, "move") }
        ForEach(w.folderRecords) { folder in
          HaruButton(verbatim: w.catalog.label(folder.id)) {
            w.organize(targets, "move", name: folder.id)
          }
        }
      }
      if targets.count == 1 {
        Divider()
        HaruButton("Move up") { w.move(row, -1) }
        HaruButton("Move down") { w.move(row, 1) }
      }
      Divider()
      HaruButton("Move to Trash", systemImage: "trash", role: .destructive) {
        if targets.count > 1 {
          w.organize(targets, "trash")
        } else {
          w.trash(row)
        }
      }
    }
  }

  var body: some View {
    GeometryReader { geometry in
      let room = geometry.size.width >= (w.splitID == nil ? 945 : 1140) + sidebarWidth - 194
      DesktopWorkspace(visible: !w.focusMode && room && libraryVisible,
                       width: $sidebarWidth, limits: 194...284) {
        libraryColumn
      } content: {
        HStack(spacing: 0) {
        if !w.focusMode && w.scope != .trash && !w.hiddenIndex
          && (w.splitID == nil || geometry.size.width >= 920)
        {
          let rows = w.visible
          VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
              if w.viewSearchActive {
                HaruCollectionSearchBar(
                  query: $w.viewSearchQuery,
                  matchCount: rows.count,
                  focusNonce: w.viewSearchFocusNonce,
                  placeholder: "Find in notes…",
                  tint: Kind.notes.tint,
                  width: w.gallery && room ? 240 : 186,
                  onCommand: { action in handleNotesViewSearch(action, rows: rows) },
                  onClose: { w.closeViewSearch() }
                )
              } else {
                Text(containerTitle)
                  .font(.title3.bold())
                  .lineLimit(1)
              }
              Spacer(minLength: 4)

              if !w.viewSearchActive {
                NoteViewMenu(w: w)
              }

              if w.scope == .all {
                Button {
                  w.create()
                } label: {
                  Image(systemName: "square.and.pencil")
                    .font(.callout)
                    .foregroundStyle(Kind.notes.tint)
                    .haruToolPill(tint: Kind.notes.tint)
                }.buttonStyle(.plain).haruTooltip(command: .newNote, title: String(localized: "New note")).accessibilityLabel("New note")
              }
            }
            ActiveFilters(w: w)
            Group {
              if w.gallery {
                LibraryGallery(w: w, rows: rows, actions: { AnyView(noteMenu($0)) })
              } else {
                LibraryRows(w: w, rows: rows, open: { w.choose($0.id, in: w.visible) },
                  actions: { AnyView(noteMenu($0)) })
              }
            }
            .floatingSelectionBarInset(w.selecting && !w.selection.isEmpty)
            Divider()
            HStack {
              Text("\(rows.count) notes", comment: "Number of notes in the current view.").foregroundStyle(.secondary)
              Spacer()
            }
          }.padding(.horizontal, 14).padding(.vertical, 18).frame(width: w.gallery && room ? 346 : room ? 258 : 244)
            .background(
              Paper(sidebar: true)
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
          Divider()
        }
        VStack(spacing: 0) {
          WindowChrome.EdgeRow(
            leadingCollapsed: w.focusMode || !(room && libraryVisible),
            leading: {
              HStack(spacing: 2) {
                if !w.focusMode {
                  if !(room && libraryVisible) {
                    WindowChrome.LeadingGroup(
                      sidebarVisible: false,
                      onToggleSidebar: {
                        if room {
                          withAnimation(HaruMotion.sidebar(reduceMotion: reduceMotion)) { libraryVisible.toggle() }
                        } else {
                          compactLibrary = true
                        }
                      },
                      canGoBack: w.canGoBack,
                      canGoForward: w.canGoForward,
                      onBack: { w.travel(back: true, in: w.visible) },
                      onForward: { w.travel(back: false, in: w.visible) },
                      searchActive: w.paletteMode == .search,
                      searchLabel: String(localized: "Search notes"),
                      tint: Kind.notes.tint,
                      onSearch: { w.openPalette(.search) }
                    )
                  } else {
                    HStack(spacing: 0) {
                      ChromeIconButton(
                        systemImage: "chevron.left",
                        label: "Back",
                        command: .navigateBack,
                        disabled: !w.canGoBack,
                        fontSize: 11.5,
                        weight: .semibold
                      ) {
                        w.travel(back: true, in: w.visible)
                      }
                      ChromeIconButton(
                        systemImage: "chevron.right",
                        label: "Forward",
                        command: .navigateForward,
                        disabled: !w.canGoForward,
                        fontSize: 11.5,
                        weight: .semibold
                      ) {
                        w.travel(back: false, in: w.visible)
                      }
                    }
                  }

                  ChromeIconButton(
                    systemImage: "list.bullet",
                    label: "Toggle note list",
                    helpText: "Toggle note list",
                    active: !w.hiddenIndex,
                    tint: Kind.notes.tint
                  ) {
                    w.hiddenIndex.toggle()
                  }
                }

                ChromeIconButton(
                  systemImage: w.focusMode
                    ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                  label: w.focusMode ? "Exit focus" : "Focus",
                  helpText: w.focusMode ? "Exit focus" : "Focus on note",
                  active: w.focusMode,
                  tint: Kind.notes.tint
                ) {
                  w.focusMode.toggle()
                }
              }
            },
            center: {
              if !w.focusMode, let row = w.item(w.selected), w.splitID == nil,
                row.revision > 0 && !row.trashed
              {
                Button {
                  w.toggleBoard(row.id)
                } label: {
                  Label(w.showsBoard(row.id) ? "Note" : "Whiteboard", systemImage: w.showsBoard(row.id) ? "note.text" : "rectangle.on.rectangle.angled")
                    .font(.callout)
                    .foregroundStyle(Kind.notes.tint)
                    .haruToolPill(tint: Kind.notes.tint)
                }
                .haruTooltip(w.showsBoard(row.id) ? "Note" : "Whiteboard")
                .buttonStyle(.plain)
              }
            },
            trailing: {
              HStack(spacing: 4) {
                if !w.focusMode, let row = w.item(w.selected), w.splitID == nil, row.revision > 0 {
                  if !row.trashed {
                    ChromeIconButton(
                      systemImage: "rectangle.split.2x1",
                      label: "Split editor",
                      helpText: "Open another note alongside this one"
                    ) {
                      w.toggleSplit()
                    }
                  }
                  actions(row)
                  if !row.trashed && w.inspecting == nil {
                    WindowChrome.TrailingGroup(
                      rightSidebarVisible: false,
                      onToggleRightSidebar: {
                        withAnimation(HaruMotion.sidebar(reduceMotion: reduceMotion)) {
                          w.inspecting = row
                        }
                      }
                    )
                  }
                } else if !w.focusMode, w.splitID != nil {
                  HaruButton("Close split", systemImage: "rectangle.split.2x1") {
                    w.toggleSplit()
                  }
                  .buttonStyle(.plain)
                  .keyboardShortcut(.cancelAction)
                  .haruToolPill()
                }
              }
            }
          )
          .buttonStyle(.plain)
          .foregroundStyle(.secondary)
          if w.scope == .trash {
            HaruTrashView(library: w)
          } else if let left = w.item(w.splitID), !left.trashed {
            HSplitView {
              pane(left, secondary: true)
              if let right = w.item(w.selected), right.id != left.id {
                pane(right, secondary: false)
              } else {
                SplitPicker(w: w, excluding: left.id).frame(minWidth: 300)
              }
            }.padding(.top, 12)
          } else if let row = w.item(w.selected) {
            if w.showsBoard(row.id) && row.revision > 0 && !w.focusMode {
              NoteBoard(w: w, id: row.id, embedded: true).id(row.id)
            } else {
              VStack(alignment: .leading, spacing: 12) {
                DocumentRecoveryNotice(library: w, id: row.id)
                Manuscript(w: w, row: row).id(row.id)
                  .disabled(w.isReadOnly(row.id))
              }
              .frame(maxWidth: w.wide ? .infinity : 680)
              .padding(.horizontal, 44).padding(.top, 28).padding(.bottom, 24)
            }
          } else {
            ContentUnavailableView {
              Label(
                w.emptyTitle,
                systemImage: w.scope == .trash ? "trash" : "square.and.pencil")
            } actions: {
              if w.filter != SearchFilter() {
                HaruButton("Clear filters") { w.clearViewFilters() }
              } else if w.scope != .all {
                HaruButton("Back to all notes") { w.browse() }
              } else {
                Button { w.create() } label: {
                  HStack { Text("New note"); HaruShortcutLabel(.newNote, compact: true) }
                }.haruTooltip(command: .newNote, title: String(localized: "New note"))
              }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        }.frame(maxWidth: .infinity).background(Paper())
        if !w.focusMode, let inspected = w.inspecting, let live = w.item(inspected.id), !live.trashed {
          Divider()
          NoteInspector(w: w, row: live, onClose: {
            withAnimation(HaruMotion.sidebar(reduceMotion: reduceMotion)) { w.inspecting = nil }
          })
          .id(live.id)
          .frame(width: 296)
          .background(Paper(sidebar: true))
          .transition(.move(edge: .trailing).combined(with: .opacity))
        }
        }
        .animation(HaruMotion.sidebar(reduceMotion: reduceMotion), value: w.inspecting != nil && !w.focusMode)
        .animation(HaruMotion.sidebar(reduceMotion: reduceMotion), value: w.hiddenIndex)
      }
    }
    .ignoresSafeArea(.container, edges: .top)
    .sheet(isPresented: $compactLibrary) { libraryColumn.frame(width: 194, height: 490).haruTooltipHost() }
    .sheet(item: $w.openBoardTarget) { NoteBoard(w: w, id: $0.id).haruTooltipHost() }
    .sheet(
      isPresented: Binding(
        get: { w.openGraphTarget != nil },
        set: { if !$0 { w.openGraphTarget = nil } }
      )
    ) {
      if let target = w.openGraphTarget {
        GraphSheet(w: w, focus: target, projection: .backlinks).haruTooltipHost()
      }
    }
    .confirmationDialog(
      "Delete “\(deletingFolder?.name ?? "Folder")”?",
      isPresented: Binding(
        get: { deletingFolder != nil },
        set: { if !$0 { deletingFolder = nil } }
      ),
      titleVisibility: .visible
    ) {
      Button("Delete Folder", role: .destructive) {
        if let folder = deletingFolder {
          _ = w.deleteFolder(folder)
        }
        deletingFolder = nil
      }
      Button("Cancel", role: .cancel) { deletingFolder = nil }
    } message: {
      let count = deletingFolder.map { f in
        w.items.filter { !$0.trashed && $0.collectionID == f.id }.count
      } ?? 0
      if count > 0 {
        Text(
          "This folder and its \(count) \(count == 1 ? "note" : "notes") will be moved to Trash."
        )
      } else {
        Text("This folder will be moved to Trash.")
      }
    }
    .onChange(of: w.splitID) { activePane = nil }.onChange(of: w.selected) {
      activePane = w.selected
      if w.inspecting != nil {
        w.inspecting = w.item(w.selected).flatMap { $0.revision > 0 && !$0.trashed ? $0 : nil }
      }
    }
  }
  private func handleNotesViewSearch(_ action: SearchAction, rows: [Note]) -> Bool {
    switch action {
    case .next:
      guard !rows.isEmpty else { return true }
      if let current = w.selected, let idx = rows.firstIndex(where: { $0.id == current }) {
        w.choose(rows[min(rows.count - 1, idx + 1)].id, in: rows)
      } else {
        w.choose(rows[0].id, in: rows)
      }
      return true
    case .previous:
      guard !rows.isEmpty else { return true }
      if let current = w.selected, let idx = rows.firstIndex(where: { $0.id == current }) {
        w.choose(rows[max(0, idx - 1)].id, in: rows)
      } else {
        w.choose(rows[0].id, in: rows)
      }
      return true
    case .submit:
      if let target = w.selected.flatMap({ id in rows.first { $0.id == id } }) ?? rows.first {
        w.choose(target.id, in: rows)
        w.focusBody = target.id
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
      if let target = w.selected.flatMap({ id in rows.first { $0.id == id } }) ?? rows.first {
        w.splitID = w.selected
        w.choose(target.id, in: rows)
      }
      w.closeViewSearch()
      return true
    }
  }

  private func browse(
    _ scope: Scope = .all, folder: String = "", filter: SearchFilter = SearchFilter()
  ) {
    let key = filter.tag.map { "tag." + $0 } ?? (filter.starred ? "pinned" : nil)
    w.browse(scope, group: folder, named: key, criteria: filter)
  }
  private func moveDroppedNotes(_ values: [String], to folderID: String?) -> Bool {
    var seen = Set<UUID>()
    let rows = values.flatMap { $0.split(whereSeparator: \.isNewline) }.compactMap { raw -> Note? in
      guard let url = URL(string: String(raw)), let id = Kind.notes.entityID(url),
        seen.insert(id).inserted, let note = w.item(id), !note.trashed, note.collectionID != folderID
      else { return nil }
      return note
    }
    if rows.contains(where: { $0.revision == 0 }) {
      for row in rows { w.assign(row, to: folderID) }
      return true
    }
    return w.organizeDrop(rows, "move", name: folderID)
  }
  private var libraryColumn: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 4) {
        WindowChrome.LeadingGroup(
          sidebarVisible: true,
          onToggleSidebar: {
            withAnimation(HaruMotion.sidebar(reduceMotion: reduceMotion)) {
              if compactLibrary { compactLibrary = false } else { libraryVisible.toggle() }
            }
          },
          searchActive: w.paletteMode == .search,
          searchLabel: String(localized: "Search notes"),
          tint: Kind.notes.tint,
          onSearch: { w.openPalette(.search) }
        )
        Spacer()
      }
      .padding(.leading, compactLibrary ? 0 : WindowChrome.trafficLightClearance - 14)
      .frame(height: WindowChrome.barHeight)
      .windowDragBackground()

      SidebarOutline(items: libraryItems, spacing: 3)
      VStack(alignment: .leading, spacing: 2) {
        Divider().padding(.bottom, 4).opacity(0.45)
        SidebarFooter(String(localized: "Trash"), icon: "trash", style: .note, tint: Kind.notes.tint,
          selected: w.scope == .trash, drop: trashDroppedNotes) {
          compactLibrary = false
          browse(.trash)
        }
      }
    }.padding([.horizontal, .bottom], 14).background(Paper(sidebar: true))
  }
  private var libraryItems: [SidebarItem] {
    func link(_ id: String, _ title: String, _ icon: String, selected: Bool = false,
      action: @escaping () -> Void
    ) -> SidebarItem {
      SidebarItem(id, title, icon: icon, style: .note, tint: Kind.notes.tint, selected: selected) {
        compactLibrary = false
        w.hiddenIndex = false
        action()
      }
    }
    var all = link("all", String(localized: "All Notes"), "note.text",
      selected: w.scope == .all && w.group.isEmpty && w.filter == SearchFilter()) { browse() }
    all.drop = { moveDroppedNotes($0, to: nil) }
    var folders = SidebarItem("folders", String(localized: "Folders"), style: .caption, height: 34)
    folders.add = .init(label: String(localized: "New folder")) {
      renamingFolderID = nil
      withAnimation(HaruMotion.taskChange(reduceMotion: reduceMotion)) { creatingFolder = true }
    }
    var items = [
      all,
      link("pinned", String(localized: "Pinned"), "pin", selected: w.namedView == "pinned") {
        browse(filter: SearchFilter(starred: true))
      },
      link("files", String(localized: "Attachments"), "paperclip") { w.filesVisible = true },
      folders,
    ]
    if creatingFolder {
      var field = SidebarItem("newFolder", "", icon: "folder", style: .note, tint: Kind.notes.tint)
      field.editor = .init(initial: "", placeholder: String(localized: "Folder name")) { text in
        creatingFolder = false
        guard let title = text?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
          let created = w.createFolder(named: title) else { return }
        browse(folder: created.id)
      }
      items.append(field)
    }
    for folder in w.folderRecords {
      var item = link("folder." + folder.id, w.catalog.label(folder.id), "folder", selected: w.group == folder.id) {
        browse(folder: folder.id)
      }
      if renamingFolderID == folder.id {
        item.editor = .init(initial: folder.name, placeholder: String(localized: "Folder name")) { text in
          if renamingFolderID == folder.id { renamingFolderID = nil }
          guard let title = text?.trimmingCharacters(in: .whitespacesAndNewlines),
            !title.isEmpty, title != folder.name else { return }
          _ = w.renameFolder(folder, to: title)
        }
      } else {
        item.drop = { moveDroppedNotes($0, to: folder.id) }
        item.actions {
          HaruButton("Rename", systemImage: "pencil") {
            creatingFolder = false
            renamingFolderID = folder.id
          }
          Divider()
          HaruButton("Delete Folder", systemImage: "trash", role: .destructive) { deletingFolder = folder }
        }
      }
      items.append(item)
    }
    let tags = w.catalog.groups(.tag)
    if !tags.isEmpty {
      items.append(SidebarItem("tags", String(localized: "Tags"), style: .caption))
      for tag in tags {
        let id = "tag." + tag.id
        items.append(link(id, tag.name, "number", selected: w.namedView == id) {
          browse(filter: SearchFilter(tag: tag.id))
        })
      }
    }
    let searches = w.catalog.groups(.search)
    if !searches.isEmpty {
      items.append(SidebarItem("searches", String(localized: "Saved views"), style: .caption))
      for saved in searches {
        let id = "search." + saved.id
        items.append(link(id, saved.name, "star", selected: w.namedView == id) {
          if let filter = saved.filter { w.openNamedView(id, criteria: filter) }
        })
      }
    }
    return items
  }

  private func trashDroppedNotes(_ values: [String]) -> Bool {
    var targets: [Note] = []
    var seen = Set<UUID>()
    for value in values {
      guard let url = URL(string: value), let id = Kind.notes.entityID(url),
        let note = w.item(id), !note.trashed
      else { continue }
      if w.selecting && w.selection.contains(note.id) {
        for selectedNote in w.visible where w.selection.contains(selectedNote.id) && !selectedNote.trashed {
          if seen.insert(selectedNote.id).inserted { targets.append(selectedNote) }
        }
      } else if seen.insert(note.id).inserted {
        targets.append(note)
      }
    }
    guard !targets.isEmpty else { return false }
    return w.organizeDrop(targets, "trash")
  }
  private func pane(_ row: Note, secondary: Bool) -> some View {
    VStack(spacing: 14) {
      HStack {
        if row.revision > 0 {
          Organize(w: w, row: row)
          Spacer()
          actions(row)
        }
      }.foregroundStyle(.secondary)
      DocumentRecoveryNotice(library: w, id: row.id)
      Manuscript(w: w, row: row, secondary: secondary, onFocus: { activePane = row.id }).id(row.id)
        .disabled(w.isReadOnly(row.id))
    }.padding(16).frame(minWidth: 310)
      .overlay(alignment: .top) {
        Rectangle().fill(Kind.notes.tint).frame(height: 2)
          .opacity((activePane ?? w.selected) == row.id ? 1 : 0)
      }
  }

  private func actions(_ row: Note) -> some View {
    HaruActionPopover {
      Text(row.name)
      HaruButton("Open in new window", systemImage: "macwindow.badge.plus") {
        openWindow(value: row.id)
      }
      if row.trashed {
        HaruButton("Restore", systemImage: "arrow.uturn.left") { w.trash(row) }
      } else {
        if row.revision > 0 { Organize(w: w, row: row) }
        if w.splitID != nil {
          HaruButton("Note details", systemImage: "info.circle") { w.inspecting = row }
        }
        HaruButton(row.pinned ? "Unpin" : "Pin", systemImage: "pin") {
          w.binding(row, \.pinned).wrappedValue.toggle()
        }
        Divider()
        HaruButton("Move “\(row.name)” to Trash", role: .destructive) { w.trash(row) }
      }
    } label: {
      Label("Actions for " + row.name, systemImage: "ellipsis.circle")
        .labelStyle(.iconOnly)
        .font(.callout)
        .haruToolPill()
    }.fixedSize().haruTooltip(
      "Actions for " + row.name)
  }
}

extension Notebook {
  func toggleSplit() {
    if let splitID {
      if selected == nil { selected = splitID }
      self.splitID = nil
    } else if let row = item(selected), row.revision > 0, !row.trashed {
      splitID = row.id
    }
  }
}

struct NoteViewCommands: View {
  @ObservedObject var w: Notebook
  var body: some View {
    HaruButton(w.hiddenIndex ? "Show Sidebar" : "Hide Sidebar") { w.hiddenIndex.toggle() }
      .keyboardShortcut("s", modifiers: [.command, .control])
    HaruButton(w.splitID == nil ? "Split Editor" : "Close Split") { w.toggleSplit() }
      .disabled(w.splitID == nil && ((w.item(w.selected)?.revision ?? 0) == 0 || w.scope == .trash))
    HaruButton(w.wide ? "Use Reading Width" : "Use Full Width") { w.wide.toggle() }
      .disabled(w.splitID != nil)
  }
}

private struct SplitPicker: View {
  @ObservedObject var w: Notebook
  let excluding: UUID
  private typealias PickerState<Value> = SwiftUI.State<Value>
  @PickerState private var query = ""
  @FocusState private var searching: Bool
  var body: some View {
    let choices = w.visible.filter {
      $0.id != excluding && !$0.trashed
        && (query.isEmpty || $0.name.localizedStandardContains(query)
          || $0.body.localizedStandardContains(query))
    }
    VStack(alignment: .leading, spacing: 16) {
      Text("Choose another note").font(.title2.bold())
      TextField("Find a note", text: $query).textFieldStyle(.roundedBorder).focused($searching)
        .focusEffectDisabled()
        .onSubmit { if let first = choices.first { w.selected = first.id } }
      if choices.isEmpty {
        Text("No other notes in this view").foregroundStyle(.secondary)
        HaruButton("Create note") { w.create() }
      }
      ScrollView {
        LazyVStack(alignment: .leading) {
          ForEach(choices) { note in
            RecordAction(title: note.name, lines: 2, symbol: "doc.text") {
              w.selected = note.id
            }
            .padding(.vertical, 7)
            .haruTooltip(note.name)
          }
        }
      }
    }.padding(22).onAppear { searching = true }
  }
}

struct NoteWindow: View {
  @ObservedObject var w: AppModel
  let id: UUID?
  @Environment(\.controlActiveState) private var controlActiveState
  @SwiftUI.State private var windowFeedback = FeedbackCenter()
  var body: some View {
    VStack {
      if let row = w.item(id) {
        DocumentRecoveryNotice(library: w, id: row.id)
        Manuscript(w: w, row: row, secondary: true).id(row.id).navigationTitle(row.name)
          .disabled(w.isReadOnly(row.id))
      } else {
        Text("This note is unavailable.")
      }
    }
    .padding(24)
    .frame(minWidth: 480, minHeight: 400)
    .environment(windowFeedback)
    .haruFeedbackHost(windowFeedback)
    .haruTooltipHost()
    .onChange(of: controlActiveState, initial: true) { _, state in
      if state == .key {
        w.feedback.setActiveWindowCenter(windowFeedback)
      } else {
        w.feedback.clearActiveWindowCenter(windowFeedback)
      }
    }
    .onDisappear {
      w.feedback.clearActiveWindowCenter(windowFeedback)
    }
  }
}
