import AppKit
import Combine

final class Product: DesktopSurface {
  static let kind = Kind.notes
  static let width: CGFloat = 1190
  private let w: AppModel
  private let defaults = UserDefaults.standard
  private var sidebarWidth: CGFloat { defaults.object(forKey: "NotesSidebarWidth") as? CGFloat ?? 194 }
  private var libraryVisible: Bool { defaults.object(forKey: "NotesLibraryVisible") as? Bool ?? true }
  private var room: Bool { bounds.width >= (w.splitID == nil ? 945 : 1140) + sidebarWidth - 194 }
  private var showLibrary: Bool { !w.focusMode && room && libraryVisible }
  private var creatingFolder = false
  private var renamingFolderID: String?
  private var compact: NSWindow?
  private var compactSidebar: Navigation?
  private let sidebar = Navigation()
  private let content = DesktopSurface(HaruColors.surfaceBase)
  private lazy var split = DesktopSplitController(sidebar: sidebar, content: content, width: sidebarWidth,
    limits: 194...284, visible: libraryVisible) { [weak self] width in
      self?.defaults.set(width, forKey: "NotesSidebarWidth")
      self?.needsLayout = true
    }
  private let index = DesktopSurface(HaruColors.surfaceSidebar)
  private let indexBorder = DesktopSurface(HaruColors.divider)
  private let bottomBorder = DesktopSurface(HaruColors.divider)
  private lazy var heading = index.addDesktopLabel("", size: 15, weight: .bold)
  private lazy var count = index.addDesktopLabel("", size: 13, color: HaruColors.textSecondary)
  private lazy var filters = DesktopFilters(w)
  private let search = HaruAppKitCollectionSearchField()
  private var lastSearch: Int?
  private lazy var display = DesktopButton("list.bullet", label: "Display options") { [weak self] in self?.showOptions() }
  private lazy var create = DesktopButton("square.and.pencil", label: "New note", tint: Kind.notes.tint) { [weak w] in w?.create() }
  private lazy var list = LibraryRows(w: w, open: { [weak w] note in
    if let w { w.choose(note.id, in: w.visible) }
  }, actions: Self.rowActions(w))
  private lazy var gallery = LibraryGallery(w: w, actions: Self.rowActions(w))
  private lazy var selection = SuiteFloatingSelectionBar(library: w)
  private let header = DesktopSurface()
  private let document = DesktopSurface(HaruColors.surfaceBase)
  private var editor: NSView?
  private var board: NSViewController?
  private var inspector: NoteInspector?
  private var inspectingID: UUID?
  private var lastSelection: UUID?
  private var currentDocument = ""
  private var splitEditor: NoteSplit?
  private lazy var sidebarButton = DesktopButton("sidebar.left", label: "Show Sidebar") { [weak self] in self?.toggleLibrary() }
  private lazy var back = DesktopButton("chevron.left", label: "Back") { [weak w] in
    if let w { w.travel(back: true, in: w.visible) }
  }
  private lazy var forward = DesktopButton("chevron.right", label: "Forward") { [weak w] in
    if let w { w.travel(back: false, in: w.visible) }
  }
  private lazy var find = DesktopButton("magnifyingglass", label: "Search notes") { [weak w] in w?.openPalette(.search) }
  private lazy var toggleList = DesktopButton("list.bullet", label: "Toggle note list") { [weak w] in w?.hiddenIndex.toggle() }
  private lazy var focus = DesktopButton("arrow.up.left.and.arrow.down.right", label: "Focus") { [weak w] in w?.focusMode.toggle() }
  private lazy var canvas = DesktopButton("", label: "Whiteboard", tint: Kind.notes.tint) { [weak w] in
    if let w, let id = w.selected { w.toggleBoard(id) }
  }
  private lazy var divide = DesktopButton("rectangle.split.2x1", label: "Split editor") { [weak w] in w?.toggleSplit() }
  private lazy var actions: DesktopButton = DesktopButton("ellipsis.circle", label: "Actions") { [weak self] in
    guard let self, let row = self.w.item(self.w.selected) else { return }
    Self.noteActions(self.actions, self.w, row)
  }
  private lazy var info = DesktopButton("sidebar.right", label: "Show note details") { [weak w] in
    if let w { w.inspecting = w.item(w.selected) }
  }

  init(w: AppModel) {
    self.w = w
    lastSelection = w.selected
    super.init(HaruColors.surfaceBase)
    addSubview(split.view)
    content.addSubview(index)
    content.addSubview(document)
    content.addSubview(header)
    header.draggable = true
    index.draggable = true
    for button in [sidebarButton, back, forward, find, toggleList, focus, canvas, divide, actions, info] {
      header.addSubview(button)
    }
    back.haruTip = .init(title: "Back", commandID: .navigateBack)
    forward.haruTip = .init(title: "Forward", commandID: .navigateForward)
    create.haruTip = .init(title: "New note", commandID: .newNote)
    for child: NSView in [search, display, create, filters, indexBorder, bottomBorder, selection] { index.addSubview(child) }
    search.accentColor = Kind.notes.tint
    search.textField.placeholderString = "Find in notes…"
    search.onCommand = { [weak self] action in
      guard let self else { return false }
      return self.handleNotesViewSearch(action, rows: self.w.visible)
    }
    search.onQueryChanged = { [weak w] in w?.viewSearchQuery = $0 }
    search.onClose = { [weak w] in w?.closeViewSearch() }
    configureSidebar(sidebar)
    refresh()
  }
  required init?(coder: NSCoder) { nil }

  private final class Navigation: DesktopSurface {
    let outline = SidebarOutline(items: [], spacing: 3)
    let header = DesktopSurface()
    let divider = DesktopSurface(HaruColors.divider)
    var footer: SidebarFooter!
    init() {
      super.init(HaruColors.surfaceSidebar)
      header.draggable = true
      addSubview(header)
      addSubview(outline)
      addSubview(divider)
    }
    required init?(coder: NSCoder) { nil }
    override func layout() {
      super.layout()
      let width = max(0, bounds.width - 28)
      header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 44)
      outline.frame = CGRect(x: 14, y: 52, width: width, height: max(0, bounds.height - 112))
      divider.frame = CGRect(x: 14, y: bounds.height - 52, width: width, height: 1)
      footer.frame = CGRect(x: 14, y: bounds.height - 45, width: width, height: 31)
    }
  }

  private func configureSidebar(_ navigation: Navigation) {
    let toggle = DesktopButton("sidebar.left", label: "Hide Sidebar") { [weak self] in self?.toggleLibrary() }
    let search = DesktopButton("magnifyingglass", label: "Search notes") { [weak self] in
      self?.dismissCompact()
      self?.w.openPalette(.search)
    }
    toggle.frame = CGRect(x: navigation === sidebar ? 76 : 14, y: 9, width: 26, height: 26)
    search.frame = toggle.frame.offsetBy(dx: 30, dy: 0)
    navigation.header.addSubview(toggle)
    navigation.header.addSubview(search)
    let footer = SidebarFooter("Trash", icon: "trash", style: .note, tint: Kind.notes.tint,
      selected: w.scope == .trash, drop: { [weak self] in self?.trashDroppedNotes($0) ?? false }) { [weak self] in
        self?.dismissCompact()
        self?.browse(.trash)
      }
    navigation.footer = footer
    navigation.addSubview(footer)
    navigation.outline.update(items: libraryItems)
  }

  private func dismissCompact() {
    if let compact { compact.sheetParent?.endSheet(compact) }
  }

  private func toggleLibrary() {
    if compact != nil { dismissCompact(); return }
    if room {
      defaults.set(!libraryVisible, forKey: "NotesLibraryVisible")
      needsLayout = true
      return
    }
    guard let window else { return }
    let navigation = Navigation()
    configureSidebar(navigation)
    let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 194, height: 490),
      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    panel.contentView = navigation
    panel.isReleasedWhenClosed = false
    installHaruTooltips(in: panel)
    compact = panel
    compactSidebar = navigation
    window.beginSheet(panel) { [weak self] _ in self?.compact = nil; self?.compactSidebar = nil }
  }

  func refresh() {
    if lastSelection != w.selected {
      lastSelection = w.selected
      if w.inspecting != nil { w.inspecting = w.item(w.selected).flatMap { $0.revision > 0 && !$0.trashed ? $0 : nil } }
    }
    sidebar.outline.update(items: libraryItems)
    compactSidebar?.outline.update(items: libraryItems)
    sidebar.footer.update(selected: w.scope == .trash)
    let rows = w.visible
    heading.stringValue = containerTitle
    heading.isHidden = w.viewSearchActive
    search.isHidden = !w.viewSearchActive
    display.isHidden = w.viewSearchActive
    display.configure(w.gallery ? "square.grid.2x2" : "list.bullet", label: "Display options")
    search.update(query: w.viewSearchQuery, matchCount: rows.count)
    if w.viewSearchActive && lastSearch != w.viewSearchFocusNonce {
      lastSearch = w.viewSearchFocusNonce
      DispatchQueue.main.async { [weak self] in self?.search.focusAndSelectAll() }
    }
    filters.update(w.activeFilterLabels)
    count.stringValue = "\(rows.count) notes"
    if w.gallery {
      list.removeFromSuperview()
      if gallery.superview == nil { index.addSubview(gallery, positioned: .below, relativeTo: selection) }
      gallery.update(rows: rows)
    } else {
      gallery.removeFromSuperview()
      if list.superview == nil { index.addSubview(list, positioned: .below, relativeTo: selection) }
      list.update(rows: rows)
    }
    selection.isHidden = !w.selecting || w.selection.isEmpty
    back.isEnabled = w.canGoBack
    forward.isEnabled = w.canGoForward
    toggleList.active = !w.hiddenIndex
    toggleList.contentTintColor = toggleList.active ? Kind.notes.tint : HaruColors.textSecondary
    focus.configure(w.focusMode ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
      label: w.focusMode ? "Exit focus" : "Focus on note", tint: w.focusMode ? Kind.notes.tint : HaruColors.textSecondary)
    focus.active = w.focusMode
    let row = w.item(w.selected)
    let boardShown = row.map { w.showsBoard($0.id) } == true
    canvas.title = boardShown ? "Note" : "Whiteboard"
    canvas.setAccessibilityLabel(canvas.title)
    canvas.haruTip = .init(title: canvas.title)
    canvas.image = NSImage(systemSymbolName: boardShown ? "note.text" : "rectangle.on.rectangle.angled", accessibilityDescription: nil)
    canvas.imagePosition = .imageLeading
    divide.configure("rectangle.split.2x1", label: w.splitID == nil ? "Split editor" : "Close split")
    actions.configure("ellipsis.circle", label: "Actions for " + (row?.name ?? "note"))
    let inspected = w.focusMode ? nil : w.item(w.inspecting?.id).flatMap { $0.trashed ? nil : $0 }
    if inspected?.id != inspectingID {
      inspector?.removeFromSuperview()
      inspectingID = inspected?.id
      inspector = inspected.map { NoteInspector(w: w, row: $0, onClose: { [weak w] in w?.inspecting = nil }) }
      if let inspector { content.addSubview(inspector) }
    }
    updateDocument(row)
    needsLayout = true
  }

  private func updateDocument(_ row: Note?) {
    let left = w.item(w.splitID).flatMap { $0.trashed ? nil : $0 }
    let canvas = row.map { w.showsBoard($0.id) && $0.revision > 0 && !w.focusMode } == true
    let key = w.scope == .trash ? "trash" : left.map { "split.\($0.id)" }
      ?? row.map { "\($0.id).\(canvas)" } ?? "empty.\(w.emptyTitle).\(w.filter != SearchFilter())"
    guard key != currentDocument else { splitEditor?.update(row); return }
    currentDocument = key
    editor?.removeFromSuperview()
    splitEditor = nil
    board = nil
    if w.scope == .trash {
      editor = HaruTrashView(library: w)
    } else if let left {
      let split = NoteSplit(w, left: left)
      split.update(row)
      splitEditor = split
      editor = split
    } else if let row {
      if canvas {
        let controller = NoteBoard(w: w, id: row.id, embedded: true)
        board = controller
        editor = controller.view
      } else {
        editor = NoteBody(w, row: row)
      }
    } else {
      let empty = DesktopSurface()
      let title = empty.addDesktopLabel(w.emptyTitle, size: 18, weight: .semibold)
      let clear = w.filter != SearchFilter()
      let action = DesktopButton("", label: clear ? "Clear filters" : "New note   ⌘N", tint: Kind.notes.tint) { [weak w] in
        if clear { w?.clearViewFilters() } else { w?.create() }
      }
      empty.frame.size = CGSize(width: 320, height: 120)
      empty.addSubview(action)
      title.alignment = .center
      title.frame = CGRect(x: 0, y: 28, width: 320, height: 26)
      action.frame = CGRect(x: 0, y: 66, width: 320, height: 26)
      editor = empty
    }
    if let editor { document.addSubview(editor) }
  }

  override func cancelOperation(_ sender: Any?) {
    if w.splitID != nil { w.toggleSplit() } else { super.cancelOperation(sender) }
  }

  override func layout() {
    super.layout()
    split.view.frame = bounds
    split.update(visible: showLibrary)
    let width = content.bounds.width
    let height = content.bounds.height
    let showIndex = !w.focusMode && w.scope != .trash && !w.hiddenIndex && (w.splitID == nil || bounds.width >= 920)
    index.isHidden = !showIndex
    let start: CGFloat = !showIndex ? 0 : w.gallery && room ? 347 : room ? 259 : 245
    let side: CGFloat = inspector == nil ? 0 : 296
    index.frame = CGRect(x: 0, y: 0, width: start, height: height)
    let iw = max(0, start - 29)
    let top: CGFloat = showLibrary ? 18 : 46
    heading.frame = CGRect(x: 14, y: top + 3, width: max(0, iw - 70), height: 21)
    display.frame = CGRect(x: start - 80, y: top, width: 26, height: 26)
    create.frame = display.frame.offsetBy(dx: 34, dy: 0)
    search.frame = CGRect(x: 14, y: top, width: max(0, iw - 34), height: 27)
    filters.frame = CGRect(x: 14, y: top + 36, width: iw, height: 38)
    let y = top + (filters.isHidden ? 36 : 84)
    let viewport: NSScrollView = w.gallery ? gallery : list
    viewport.frame = CGRect(x: 14, y: y, width: iw, height: max(0, height - y - (selection.isHidden ? 57 : 105)))
    indexBorder.frame = CGRect(x: start - 1, y: 0, width: 1, height: height)
    bottomBorder.frame = CGRect(x: 14, y: height - 46, width: iw, height: 1)
    count.frame = CGRect(x: 14, y: height - 36, width: iw, height: 18)
    selection.frame = CGRect(x: 6, y: height - 66, width: max(0, start - 12), height: 58)
    inspector?.frame = CGRect(x: width - side, y: 0, width: side, height: height)
    let mainWidth = max(0, width - side - start)
    header.frame = CGRect(x: start, y: 0, width: mainWidth, height: 44)
    layoutHeader(width: mainWidth, inset: start == 0 && !showLibrary ? 76 : 16)
    document.frame = CGRect(x: start, y: 44, width: mainWidth, height: max(0, height - 44))
    if editor is NoteBody {
      let bodyWidth = min(w.wide ? mainWidth : 680, max(0, mainWidth - 88))
      editor?.frame = CGRect(x: (mainWidth - bodyWidth) / 2, y: 28, width: bodyWidth, height: max(0, height - 96))
    } else if currentDocument.hasPrefix("empty") {
      editor?.frame.origin = CGPoint(x: (mainWidth - 320) / 2, y: document.bounds.midY - 60)
    } else {
      let inset: CGFloat = splitEditor == nil ? 0 : 12
      editor?.frame = CGRect(x: 0, y: inset, width: mainWidth, height: max(0, document.bounds.height - inset))
    }
  }

  private func layoutHeader(width: CGFloat, inset: CGFloat) {
    let row = w.item(w.selected)
    let saved = (row?.revision ?? 0) > 0
    let live = saved && row?.trashed == false
    let single = w.splitID == nil
    var x = inset, right = width - 12
    for button in [sidebarButton, back, forward, find, toggleList, focus] {
      button.isHidden = (w.focusMode && button !== focus) || (showLibrary && (button === sidebarButton || button === find))
      if !button.isHidden {
        button.frame = CGRect(x: x, y: 9, width: 26, height: 26)
        x += 28
      }
    }
    info.isHidden = w.focusMode || !single || !live || inspector != nil
    actions.isHidden = w.focusMode || !single || !saved
    divide.isHidden = w.focusMode || (single && !live)
    for button in [info, actions, divide] where !button.isHidden {
      right -= 30
      button.frame = CGRect(x: right, y: 9, width: 26, height: 26)
    }
    canvas.isHidden = w.focusMode || !live || !single
    if !canvas.isHidden {
      let iconOnly = right - x < 122
      canvas.imagePosition = iconOnly ? .imageOnly : .imageLeading
      canvas.frame = CGRect(x: x + 5, y: 9, width: iconOnly ? 26 : 108, height: 26)
    }
  }

  private func showOptions() {
    let w = self.w
    display.presentActions { menu in
      if w.scope != .trash {
        menu.add("List", "list.bullet", selected: !w.gallery) { w.gallery = false }
        menu.add("Gallery", "square.grid.2x2", selected: w.gallery) { w.gallery = true }
        menu.separator()
      }
      for (id, title, symbol) in [
        ("recent", "Recently edited", "clock"), ("oldest", "Oldest first", "clock.arrow.circlepath"),
        ("title", "Title", "textformat.abc"), ("manual", "Manual", "line.3.horizontal")
      ] { menu.add(title, symbol, selected: w.sort == id) { w.sort = id } }
      menu.separator()
      if w.scope != .trash {
        menu.add("Use as Default for Notes") { w.useViewAsDefault() }
      }
      menu.add("Reset View to Default") { w.resetView() }
    }
  }

  private static func rowActions(_ w: Notebook) -> LibraryCell.Actions {
    { row, close in
      let menu = DesktopActionMenu(close: close)
      let targets = w.selecting && w.selection.contains(row.id) ? w.visible.filter { w.selection.contains($0.id) } : [row]
      if row.trashed {
        menu.add("Restore", "arrow.uturn.left") {
          if targets.count > 1 { w.organize(targets, "restore") } else { w.trash(row) }
        }
        return menu
      }
      if targets.count == 1 {
        menu.add(row.pinned ? "Unpin" : "Pin", "pin") { w.update(row.id) { $0.pinned.toggle() } }
      }
      menu.add("Move to Unfiled", "folder") { w.organize(targets, "move") }
      for folder in w.folderRecords {
        menu.add("Move to " + w.catalog.label(folder.id), "folder") { w.organize(targets, "move", name: folder.id) }
      }
      if targets.count == 1 {
        menu.separator()
        menu.add("Move up", "arrow.up") { w.move(row, -1) }
        menu.add("Move down", "arrow.down") { w.move(row, 1) }
      }
      menu.separator()
      menu.add("Move to Trash", "trash", destructive: true) {
        if targets.count > 1 { w.organize(targets, "trash") } else { w.trash(row) }
      }
      return menu
    }
  }

  fileprivate static func noteActions(_ button: DesktopButton, _ w: Notebook, _ row: Note) {
    button.presentActions { menu in
      menu.add("Open in new window", "macwindow.badge.plus") { (NSApp.delegate as? Delegate)?.showNote(row.id) }
      if row.trashed {
        menu.add("Restore", "arrow.uturn.left") { w.trash(row) }
        return
      }
      if w.splitID != nil { menu.add("Note details", "info.circle") { w.inspecting = row } }
      menu.add(row.pinned ? "Unpin" : "Pin", "pin") { w.update(row.id) { $0.pinned.toggle() } }
      menu.separator()
      menu.organize(w, row: row)
      menu.separator()
      menu.add("Move “" + row.name + "” to Trash", "trash", destructive: true) { w.trash(row) }
    }
  }

  private func delete(_ folder: CollectionRecord) {
    guard let window else { return }
    let alert = NSAlert()
    alert.messageText = "Delete “" + folder.name + "”?"
    let n = w.items.filter { !$0.trashed && $0.collectionID == folder.id }.count
    alert.informativeText = n == 0 ? "This folder will be moved to Trash."
      : "This folder and its \(n) \(n == 1 ? "note" : "notes") will be moved to Trash."
    alert.addButton(withTitle: "Delete Folder").hasDestructiveAction = true
    alert.addButton(withTitle: "Cancel")
    alert.beginSheetModal(for: window) { [weak w] result in
      if result == .alertFirstButtonReturn { _ = w?.deleteFolder(folder) }
    }
  }
  private var containerTitle: String {
    if w.scope == .trash { return String(localized: "Trash") }
    if w.filter.starred { return "Pinned" }
    if let tag = w.tagFilter { return "#" + w.catalog.label(tag) }
    return w.group.isEmpty ? String(localized: "All Notes") : w.catalog.label(w.group)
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

  private var libraryItems: [SidebarItem] {
    let w = self.w
    func link(_ id: String, _ title: String, _ icon: String, selected: Bool = false,
      action: @escaping () -> Void
    ) -> SidebarItem {
      SidebarItem(id, title, icon: icon, style: .note, tint: Kind.notes.tint, selected: selected) { [weak self] in
        self?.dismissCompact()
        w.hiddenIndex = false
        action()
      }
    }
    var all = link("all", "All Notes", "note.text",
      selected: w.scope == .all && w.group.isEmpty && w.filter == SearchFilter()) { [weak self] in self?.browse() }
    all.drop = { [weak self] in self?.moveDroppedNotes($0, to: nil) ?? false }
    var folders = SidebarItem("folders", "Folders", style: .caption, height: 34)
    folders.add = .init(label: "New folder") { [weak self] in
      self?.renamingFolderID = nil
      self?.creatingFolder = true
      self?.refresh()
    }
    var items = [
      all,
      link("pinned", "Pinned", "pin", selected: w.namedView == "pinned") { [weak self] in
        self?.browse(filter: SearchFilter(starred: true))
      },
      link("files", "Attachments", "paperclip") { w.filesVisible = true },
      folders,
    ]
    if creatingFolder {
      var field = SidebarItem("newFolder", "", icon: "folder", style: .note, tint: Kind.notes.tint)
      field.editor = .init(initial: "", placeholder: "Folder name") { [weak self] text in
        self?.creatingFolder = false
        defer { self?.refresh() }
        guard let title = text?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
          let created = w.createFolder(named: title) else { return }
        self?.browse(folder: created.id)
      }
      items.append(field)
    }
    for folder in w.folderRecords {
      var item = link("folder." + folder.id, w.catalog.label(folder.id), "folder", selected: w.group == folder.id) {
        [weak self] in self?.browse(folder: folder.id)
      }
      if renamingFolderID == folder.id {
        item.editor = .init(initial: folder.name, placeholder: "Folder name") { [weak self] text in
          self?.renamingFolderID = nil
          defer { self?.refresh() }
          guard let title = text?.trimmingCharacters(in: .whitespacesAndNewlines),
            !title.isEmpty, title != folder.name else { return }
          _ = w.renameFolder(folder, to: title)
        }
      } else {
        item.drop = { [weak self] in self?.moveDroppedNotes($0, to: folder.id) ?? false }
        item.menu = { [weak self] close in
          let menu = DesktopActionMenu(close: close)
          menu.add("Rename", "pencil") { [weak self] in
            self?.creatingFolder = false
            self?.renamingFolderID = folder.id
            self?.refresh()
          }
          menu.separator()
          menu.add("Delete Folder", "trash", destructive: true) { [weak self] in self?.delete(folder) }
          return menu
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
          [weak self] in self?.browse(filter: SearchFilter(tag: tag.id))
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
}

private final class NoteBody: DesktopSurface {
  private let editor: Manuscript
  private let notice: NSView
  init(_ w: Notebook, row: Note, secondary: Bool = false, onFocus: @escaping () -> Void = {}) {
    editor = Manuscript(w: w, row: row, secondary: secondary, onFocus: onFocus)
    notice = DocumentRecoveryNotice(library: w, id: row.id)
    super.init(HaruColors.surfaceBase)
    addSubview(editor)
    addSubview(notice)
  }
  required init?(coder: NSCoder) { nil }
  override func layout() {
    super.layout()
    let height = max(0, notice.intrinsicContentSize.height)
    notice.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
    let y = height == 0 ? 0 : height + 12
    editor.frame = CGRect(x: 0, y: y, width: bounds.width, height: max(0, bounds.height - y))
  }
}

private final class NoteSplit: NSSplitView {
  private let w: Notebook
  private let leftID: UUID
  private var rightID: UUID?
  private var activeID: UUID? { didSet { updateFocus() } }
  init(_ w: Notebook, left: Note) {
    self.w = w
    leftID = left.id
    super.init(frame: .zero)
    isVertical = true
    dividerStyle = .thin
    addArrangedSubview(pane(left, secondary: true))
  }
  required init?(coder: NSCoder) { nil }
  private func updateFocus() {
    for case let pane as Pane in arrangedSubviews { pane.line.isHidden = pane.id != activeID }
  }
  private func pane(_ row: Note, secondary: Bool) -> Pane {
    let view = Pane(w, row: row, secondary: secondary) { [weak self] in self?.activeID = row.id }
    view.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
    return view
  }
  func update(_ row: Note?) {
    for case let pane as Pane in arrangedSubviews { pane.refresh() }
    let note = row.flatMap { $0.id == leftID ? nil : $0 }
    guard rightID != note?.id || arrangedSubviews.count == 1 else { return }
    if arrangedSubviews.count == 2 { arrangedSubviews[1].removeFromSuperview() }
    rightID = note?.id
    if let note { addArrangedSubview(pane(note, secondary: false)) }
    else { addArrangedSubview(SplitPicker(w, excluding: leftID)) }
    activeID = note?.id ?? leftID
    adjustSubviews()
  }
  private final class Pane: DesktopSurface {
    let id: UUID
    private let w: Notebook
    let line = DesktopSurface(Kind.notes.tint)
    private let more = DesktopButton("ellipsis.circle", label: "Actions") {}
    private let folder = DesktopButton("", label: "Organize") {}
    private let body: NoteBody
    init(_ w: Notebook, row: Note, secondary: Bool, focus: @escaping () -> Void) {
      self.w = w
      id = row.id
      body = NoteBody(w, row: row, secondary: secondary, onFocus: focus)
      super.init(HaruColors.surfaceBase)
      for view: NSView in [line, more, folder, body] { addSubview(view) }
      more.run = { [weak more, weak w] in
        if let more, let w, let current = w.item(row.id) { Product.noteActions(more, w, current) }
      }
      folder.run = { [weak folder, weak w] in
        if let folder, let w, let current = w.item(row.id) {
          folder.presentActions { $0.organize(w, row: current) }
        }
      }
      refresh()
    }
    required init?(coder: NSCoder) { nil }
    func refresh() {
      guard let current = w.item(id) else { return }
      more.isHidden = current.revision == 0
      folder.isHidden = more.isHidden
      folder.title = current.collectionID.map { w.catalog.label($0) } ?? "Organize"
    }
    override func layout() {
      super.layout()
      line.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 2)
      folder.frame = CGRect(x: 16, y: 16, width: min(180, max(0, bounds.width - 68)), height: 26)
      more.frame = CGRect(x: bounds.width - 42, y: 16, width: 26, height: 26)
      body.frame = CGRect(x: 16, y: 56, width: max(0, bounds.width - 32), height: max(0, bounds.height - 72))
    }
  }
}

private final class SplitPicker: DesktopSurface, NSSearchFieldDelegate, NSTableViewDelegate, NSTableViewDataSource {
  private let w: Notebook
  private let excluded: UUID
  private let search = NSSearchField()
  private let table = NSTableView()
  private let scroll = NSScrollView()
  private lazy var heading = addDesktopLabel("Choose another note", size: 17, weight: .bold)
  private lazy var empty = addDesktopLabel("No other notes in this view", size: 13, color: .secondaryLabelColor)
  private lazy var create = DesktopButton("", label: "Create note", tint: Kind.notes.tint) { [weak w] in w?.create() }
  private var choices = [Note]()
  init(_ w: Notebook, excluding: UUID) {
    self.w = w
    excluded = excluding
    super.init(HaruColors.surfaceBase)
    search.delegate = self
    search.target = self
    search.action = #selector(submit)
    search.sendsWholeSearchString = true
    search.placeholderString = "Find a note"
    table.addTableColumn(NSTableColumn(identifier: .init("note")))
    table.headerView = nil
    table.rowHeight = 36
    table.style = .plain
    table.delegate = self
    table.dataSource = self
    table.target = self
    table.action = #selector(choose)
    table.backgroundColor = .clear
    scroll.drawsBackground = false
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    for view: NSView in [search, scroll, create] { addSubview(view) }
    reload()
  }
  required init?(coder: NSCoder) { nil }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    DispatchQueue.main.async { [weak self] in if let self { self.window?.makeFirstResponder(self.search) } }
  }
  override func layout() {
    super.layout()
    let width = max(0, bounds.width - 44)
    heading.frame = CGRect(x: 22, y: 22, width: width, height: 24)
    search.frame = CGRect(x: 22, y: 62, width: width, height: 26)
    scroll.frame = CGRect(x: 22, y: 104, width: width, height: max(0, bounds.height - 126))
    empty.frame = CGRect(x: 22, y: 104, width: width, height: 22)
    create.frame = CGRect(x: 22, y: 138, width: 100, height: 26)
  }
  private func reload() {
    let query = search.stringValue
    choices = w.visible.filter { $0.id != excluded && !$0.trashed && (query.isEmpty
        || $0.name.localizedStandardContains(query) || $0.body.localizedStandardContains(query)) }
    empty.isHidden = !choices.isEmpty
    create.isHidden = !choices.isEmpty
    scroll.isHidden = choices.isEmpty
    table.reloadData()
  }
  func controlTextDidChange(_ notification: Notification) { reload() }
  @objc private func submit() { if let row = choices.first, !search.stringValue.isEmpty { w.selected = row.id } }
  @objc private func choose() { if choices.indices.contains(table.clickedRow) { w.selected = choices[table.clickedRow].id } }
  func numberOfRows(in tableView: NSTableView) -> Int { choices.count }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    let name = choices[row].name
    let button = DesktopButton("doc.text", label: name) { [weak self] in
      guard let self, self.choices.indices.contains(row) else { return }
      self.w.selected = self.choices[row].id
    }
    button.title = name
    button.imagePosition = .imageLeading
    button.alignment = .left
    button.lineBreakMode = .byTruncatingTail
    return button
  }
}

final class NoteWindow: DesktopSurface {
  private let w: Notebook
  private let id: UUID
  private let feedback = FeedbackCenter()
  private var body: NoteBody?
  private var changes: AnyCancellable?
  private lazy var missing = addDesktopLabel("This note is unavailable.", size: 13)
  init(w: AppModel, id: UUID) {
    self.w = w
    self.id = id
    super.init(HaruColors.surfaceBase)
    changes = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refresh() }
  }
  required init?(coder: NSCoder) { nil }
  override func viewWillMove(toWindow next: NSWindow?) {
    if let window {
      NotificationCenter.default.removeObserver(self, name: nil, object: window)
      resign()
    }
    super.viewWillMove(toWindow: next)
  }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard let window else { return }
    NotificationCenter.default.addObserver(self, selector: #selector(enter), name: NSWindow.didBecomeKeyNotification, object: window)
    NotificationCenter.default.addObserver(self, selector: #selector(resign), name: NSWindow.didResignKeyNotification, object: window)
    installHaruTooltips(in: window)
    installHaruFeedback(feedback, in: window) { 0 }
    refresh()
  }
  @objc private func enter() { w.feedback.setActiveWindowCenter(feedback) }
  @objc private func resign() { w.feedback.clearActiveWindowCenter(feedback) }
  private func refresh() {
    if let row = w.item(id) {
      if body == nil {
        let note = NoteBody(w, row: row, secondary: true)
        addSubview(note, positioned: .below, relativeTo: nil)
        body = note
      }
      window?.title = row.name
    } else { body?.removeFromSuperview(); body = nil }
    missing.isHidden = body != nil
    needsLayout = true
  }
  override func layout() {
    super.layout()
    body?.frame = bounds.insetBy(dx: 24, dy: 24)
    missing.frame = CGRect(x: 24, y: 24, width: bounds.width - 48, height: 24)
  }
}
