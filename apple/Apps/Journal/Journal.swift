import AppKit

final class Product: DesktopSurface {
  static let kind = Kind.journal
  static let width: CGFloat = 1140
  private let w: Diary
  private let defaults = UserDefaults.standard
  private var sidebarVisible: Bool { defaults.object(forKey: "JournalSidebarVisible") as? Bool ?? true }
  private var rightVisible: Bool { defaults.bool(forKey: "JournalRightSidebarVisible") }
  private var openedEntryID: UUID? { didSet { w.showingDetail = openedEntryID != nil } }
  private var lastVisit: Int
  private var lastViewport: Int
  private var lastDraft: UUID?
  private var lastMode: JournalViewMode
  private var lastSearch: Int?
  private var pane: NSView?
  private var paneKey = ""
  private let content = DesktopSurface(HaruColors.surfaceBase)
  private let header = DesktopSurface()
  private let search = HaruAppKitCollectionSearchField()
  private lazy var sidebar = JournalSidebar(w: w) { [weak self] in self?.openedEntryID = nil }
  private lazy var split = DesktopSplitController(sidebar: sidebar, content: content,
    width: defaults.object(forKey: "JournalSidebarWidth") as? CGFloat ?? 230,
    limits: 200...320, visible: sidebarVisible) { width in
      UserDefaults.standard.set(width, forKey: "JournalSidebarWidth")
    }
  private lazy var timeline = JournalTimeline(w: w, open: { [weak self] in self?.open($0) })
  private lazy var right = JournalRightSidebar(w) { [weak self] in self?.toggleDetails() }
  private lazy var toggle = DesktopButton("sidebar.left", label: "Hide Sidebar") { [weak self] in
    guard let self else { return }
    self.defaults.set(!self.sidebarVisible, forKey: "JournalSidebarVisible")
    self.refresh()
  }
  private lazy var back = DesktopButton("chevron.left", label: "Back") { [weak self] in
    guard let self else { return }
    if self.w.canGoBack { self.w.travel(back: true, in: self.w.visible) }
    else { self.openedEntryID = nil; self.refresh() }
  }
  private lazy var forward = DesktopButton("chevron.right", label: "Forward") { [weak w] in
    if let w { w.travel(back: false, in: w.visible) }
  }
  private lazy var find = DesktopButton("magnifyingglass", label: "Search journal") { [weak w] in w?.openPalette(.search) }
  private lazy var create = DesktopButton("square.and.pencil", label: "New Entry") { [weak self] in
    self?.w.create(today: true)
    self?.openedEntryID = self?.w.selected
  }
  private lazy var details = DesktopButton("sidebar.right", label: "Show contextual sidebar") { [weak self] in self?.toggleDetails() }

  init(w: AppModel) {
    self.w = w
    lastVisit = w.visitNumber
    lastViewport = w.viewportRevision
    lastDraft = w.blankPage?.id
    lastMode = w.viewMode
    super.init(HaruColors.surfaceBase)
    if w.scope == .all && w.blankPage == nil && w.filter == SearchFilter() { w.history = true }
    addSubview(split.view)
    header.draggable = true
    content.addSubview(header)
    content.addSubview(right)
    header.addSubview(search)
    header.addSubview(create)
    header.addSubview(details)
    create.haruTip = .init(title: "New Entry", commandID: .newJournalEntry)
    back.haruTip = .init(title: "Back", commandID: .navigateBack)
    forward.haruTip = .init(title: "Forward", commandID: .navigateForward)
    search.accentColor = Kind.journal.tint
    search.textField.placeholderString = "Find in journal…"
    search.onCommand = { [weak self] in self?.handleJournalViewSearch($0) ?? false }
    search.onQueryChanged = { [weak w] in w?.viewSearchQuery = $0 }
    search.onClose = { [weak w] in w?.closeViewSearch() }
    refresh()
  }
  required init?(coder: NSCoder) { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
  }

  override func keyDown(with event: NSEvent) {
    if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
      event.keyCode == 51 || event.keyCode == 117,
      let window, window.isKeyWindow,
      window.interaction.permits(.keyboardCommand, self),
      !(window.firstResponder is NSTextView),
      let timeline = pane as? JournalTimeline, timeline.deleteSelectedEntry()
    {
      return
    }
    super.keyDown(with: event)
  }

  private func toggleDetails() {
    defaults.set(!rightVisible, forKey: "JournalRightSidebarVisible")
    refresh()
  }
  private func open(_ row: Entry) {
    w.selectEntry(row)
    openedEntryID = row.id
  }
  private func write(_ date: Date) {
    w.create(on: date)
    openedEntryID = w.selected
  }
  func refresh() {
    if lastVisit != w.visitNumber {
      lastVisit = w.visitNumber
      openedEntryID = w.returningToList ? nil : w.selected
    }
    if lastMode != w.viewMode {
      lastMode = w.viewMode
      if w.reviewTarget == nil && !w.showingDetail { openedEntryID = nil }
    }
    if lastViewport != w.viewportRevision {
      lastViewport = w.viewportRevision
      if w.reviewTarget == nil { openedEntryID = nil }
    }
    if lastDraft != w.blankPage?.id {
      lastDraft = w.blankPage?.id
      if let lastDraft { openedEntryID = lastDraft }
    }
    if let target = w.reviewTarget {
      openedEntryID = target
      DispatchQueue.main.async { [weak w] in if w?.reviewTarget == target { w?.reviewTarget = nil } }
    }
    if let id = openedEntryID, let current = w.item(id) {
      // A restored entry must not stay open as an editable document in Trash,
      // and a trashed entry must not remain open in a live journal view.
      if (w.scope == .trash && !current.trashed) || (w.scope != .trash && current.trashed) {
        openedEntryID = nil
      }
    } else if openedEntryID != nil {
      openedEntryID = nil
    }
    let entry = openedEntryID.flatMap { w.item($0) }
    let key = entry.map { $0.id.uuidString } ?? (w.scope == .trash ? "trash" : w.viewMode.rawValue)
    if paneKey != key {
      paneKey = key
      pane?.removeFromSuperview()
      if let entry {
        pane = JournalEditorPane(w: w, row: entry)
      } else if w.scope == .trash {
        pane = HaruTrashView(library: w)
      } else {
        let open: (Entry) -> Void = { [weak self] in self?.open($0) }
        switch w.viewMode {
        case .timeline: pane = timeline
        case .calendar: pane = JournalCalendar(w: w, open: open, write: { [weak self] in self?.write($0) })
        case .media: pane = JournalMedia(w: w, open: open)
        case .maps: pane = JournalMaps(w: w, open: open)
        }
      }
      if let pane { content.addSubview(pane, positioned: .below, relativeTo: header) }
    }
    if let entry { (pane as? JournalEditorPane)?.update(entry) }
    (pane as? JournalTimeline)?.update()
    right.isHidden = !rightVisible
    if rightVisible { right.update(w.item(openedEntryID) ?? w.item(w.selected)) }
    split.update(visible: sidebarVisible)
    sidebar.update()
    let parent = sidebarVisible ? sidebar.header : header
    for button in [toggle, back, forward, find] where button.superview !== parent { parent.addSubview(button) }
    toggle.configure("sidebar.left", label: sidebarVisible ? "Hide Sidebar" : "Show Sidebar")
    back.isEnabled = w.canGoBack || openedEntryID != nil
    forward.isEnabled = w.canGoForward
    find.active = w.paletteMode == .search
    create.isHidden = w.scope == .trash
    details.isHidden = rightVisible
    search.isHidden = !w.viewSearchActive || openedEntryID != nil
    search.update(query: w.viewSearchQuery, matchCount: w.visible.count)
    if !search.isHidden && lastSearch != w.viewSearchFocusNonce {
      lastSearch = w.viewSearchFocusNonce
      DispatchQueue.main.async { [weak self] in self?.search.focusAndSelectAll() }
    }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    split.view.frame = bounds
    let width = max(0, content.bounds.width - (rightVisible ? 297 : 0))
    let height = content.bounds.height
    for (i, button) in [toggle, back, forward, find].enumerated() {
      button.frame = CGRect(x: 76 + CGFloat(i) * 29, y: 9, width: 26, height: 26)
    }
    header.frame = CGRect(x: 0, y: 0, width: width, height: 44)
    details.frame = CGRect(x: width - 42, y: 9, width: 26, height: 26)
    create.frame = details.frame.offsetBy(dx: rightVisible ? 0 : -32, dy: 0)
    search.frame = CGRect(x: create.frame.minX - 210, y: 8, width: 204, height: 28)
    pane?.frame = CGRect(x: 0, y: 44, width: width, height: max(0, height - 44))
    right.frame = CGRect(x: width + 1, y: 0, width: 296, height: height)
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
}

private final class JournalSidebar: DesktopSurface {
  private let w: Diary
  let header = DesktopSurface()
  private let outline = SidebarOutline(items: [], spacing: 4, inset: 10)
  private let border = DesktopSurface(HaruColors.divider)
  private let bottom = DesktopSurface(HaruColors.divider.withAlphaComponent(0.45))
  private var tiles = [Tile]()
  private var footer: SidebarFooter!

  private final class Tile: HaruTooltipNSButton {
    let mode: JournalViewMode
    let w: Diary
    let choose: () -> Void
    var active = false { didSet { needsDisplay = true; setAccessibilitySelected(active) } }
    private var popup: NSPopover?
    init(_ mode: JournalViewMode, _ w: Diary, choose: @escaping () -> Void) {
      self.mode = mode
      self.w = w
      self.choose = choose
      super.init(frame: .zero)
      title = mode.rawValue
      haruTip = .init(title: title)
      setAccessibilityLabel(title)
      target = self
      action = #selector(selectMode)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func selectMode() {
      if window?.interaction.permits(.activate, self) == true { w.chooseMode(mode); choose() }
    }
    override func mouseDown(with event: NSEvent) {
      if event.modifierFlags.contains(.control) { rightMouseDown(with: event) }
      else { super.mouseDown(with: event) }
    }
    override func rightMouseDown(with event: NSEvent) {
      guard window?.interaction.permits(.activate, self) == true else { return }
      let panel = NSPopover()
      let actions = DesktopActionMenu { [weak panel] in panel?.close() }
      actions.add("Use as Default for Journals") { [w, mode] in w.chooseMode(mode); w.useViewAsDefault() }
      actions.add("Reset View to Default") { [w] in w.resetView() }
      panel.behavior = .transient
      panel.contentViewController = actions
      _ = actions.view
      panel.contentSize = actions.preferredContentSize
      popup = panel
      panel.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
    }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
      let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 11, yRadius: 11)
      (active ? Kind.journal.stamp : HaruColors.primaryTone(opacity: isHighlighted ? 0.1 : 0.055)).setFill()
      path.fill()
      if !active { HaruColors.primaryTone(opacity: 0.07).setStroke(); path.stroke() }
      let tint = active ? HaruColors.onPrimaryAction : Kind.journal.tint
      let glyph = NSImage(systemSymbolName: mode.icon, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 16, weight: .semibold).applying(.init(paletteColors: [tint])))
      glyph?.draw(at: CGPoint(x: 11, y: 10), from: .zero, operation: .sourceOver, fraction: 1)
      (title as NSString).draw(at: CGPoint(x: 11, y: bounds.height - 23), withAttributes: [
        .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
        .foregroundColor: active ? HaruColors.onPrimaryAction : HaruColors.textPrimary])
    }
  }

  init(w: Diary, onSelectMode: @escaping () -> Void) {
    self.w = w
    super.init(HaruColors.surfaceSidebar)
    header.draggable = true
    for view in [header, border, bottom] { addSubview(view) }
    addSubview(outline)
    tiles = JournalViewMode.allCases.map { Tile($0, w, choose: onSelectMode) }
    for tile in tiles { addSubview(tile) }
    footer = SidebarFooter("Trash", icon: "trash", style: .journal, tint: Kind.journal.tint,
      selected: w.scope == .trash, drop: { [weak self] in self?.trashDroppedEntries($0) ?? false }) {
        w.browse(.trash)
        onSelectMode()
      }
    addSubview(footer)
  }
  required init?(coder: NSCoder) { nil }
  func update() {
    for tile in tiles { tile.active = w.scope == .all && w.viewMode == tile.mode }
    outline.update(items: journalItems)
    footer.update(selected: w.scope == .trash)
  }
  override func layout() {
    super.layout()
    let width = bounds.width
    let tileWidth = max(0, (width - 32) / 2)
    header.frame = CGRect(x: 0, y: 0, width: width, height: 44)
    for (i, tile) in tiles.enumerated() {
      tile.frame = CGRect(x: 12 + CGFloat(i % 2) * (tileWidth + 8), y: 56 + CGFloat(i / 2) * 66,
        width: tileWidth, height: 58)
    }
    border.frame = CGRect(x: 12, y: 194, width: max(0, width - 24), height: 1)
    outline.frame = CGRect(x: 0, y: 209, width: width, height: max(0, bounds.height - 268))
    bottom.frame = CGRect(x: 12, y: bounds.height - 46, width: max(0, width - 24), height: 1)
    footer.frame = CGRect(x: 10, y: bounds.height - 38, width: max(0, width - 20), height: 28)
  }

  private func edit(_ journal: CollectionRecord?) {
    guard let window else { return }
    let alert = NSAlert()
    alert.messageText = journal == nil ? "New Journal" : "Rename Journal"
    let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 275, height: 24))
    field.placeholderString = "Journal name"
    field.stringValue = journal?.name ?? ""
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    alert.addButton(withTitle: journal == nil ? "Create" : "Save")
    alert.addButton(withTitle: "Cancel")
    alert.beginSheetModal(for: window) { [w] result in
      let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard result == .alertFirstButtonReturn, !name.isEmpty else { return }
      if let journal { _ = w.renameJournal(journal, to: name) }
      else { _ = w.saveGroup(CollectionRecord(kind: .journal, name: name)) }
    }
  }
  private func delete(_ journal: CollectionRecord) {
    guard let window else { return }
    let count = w.journalCounts.byJournal[journal.id, default: 0]
    let alert = NSAlert()
    alert.messageText = "Delete “" + journal.name + "”?"
    alert.informativeText = count == 0 ? "This journal will be moved to Trash."
      : "This journal and its \(count) \(count == 1 ? "entry" : "entries") will be moved to Trash."
    alert.addButton(withTitle: "Delete Journal").hasDestructiveAction = true
    alert.addButton(withTitle: "Cancel")
    alert.beginSheetModal(for: window) { [w] result in
      if result == .alertFirstButtonReturn { _ = w.deleteJournal(journal) }
    }
  }
  private var journalItems: [SidebarItem] {
    let tint = Kind.journal.tint
    var heading = SidebarItem("heading", String(localized: "Journals"), style: .journalHeading)
    let w = self.w
    heading.add = .init(label: "New Journal") { [weak self] in self?.edit(nil) }
    var all = SidebarItem("all", String(localized: "All Journals"), icon: "books.vertical",
      style: .journal, tint: tint, selected: w.scope == .all && w.journalID == nil && w.namedView == nil,
      count: w.journalCounts.total) { w.selectJournal(nil) }
    all.drop = { [weak self] in self?.moveDroppedEntries($0, to: nil) ?? false }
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
    for group in w.catalog.groups(.journal) {
      var entry = SidebarItem("journal." + group.id, group.name, icon: "book.closed",
        style: .journal, tint: tint, selected: w.scope == .all && w.journalID == group.id,
        count: w.journalCounts.byJournal[group.id, default: 0]) { w.selectJournal(group.id) }
      entry.menu = { [weak self] close in
        let menu = DesktopActionMenu(close: close)
        menu.add("Rename…", "pencil") { [weak self] in self?.edit(group) }
        menu.separator()
        menu.add("Delete Journal…", "trash", destructive: true) { [weak self] in self?.delete(group) }
        return menu
      }
      entry.drop = { [weak self] in self?.moveDroppedEntries($0, to: group.id) ?? false }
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

private final class JournalTimeline: DesktopSurface {
  private let w: Diary
  private let list: LibraryRows
  private let filters: DesktopFilters
  private lazy var heading = addDesktopLabel("", size: 17, weight: .bold)
  private lazy var count = addDesktopLabel("", size: 11, color: HaruColors.textSecondary)
  private lazy var missing = addDesktopLabel("", size: 18, weight: .semibold)
  private lazy var find = DesktopButton("magnifyingglass", label: "Search journal") { [weak w] in w?.openPalette(.search) }
  private lazy var create = DesktopButton("square.and.pencil", label: "New Entry", tint: Kind.journal.tint) { [weak w] in
    w?.create(today: true)
  }
  private lazy var done = DesktopButton("", label: "Done", tint: Kind.journal.tint) { [weak w] in w?.endSelection() }
  private lazy var selection = SuiteFloatingSelectionBar(library: w)
  private lazy var emptyAction = DesktopButton("", label: "New Entry", tint: Kind.journal.tint) { [weak w] in
    guard let w else { return }
    if w.scope == .trash {
      w.browse(.all)
      return
    }
    let searching = !w.query.isEmpty
      || !w.viewSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    if w.filter != SearchFilter() || searching {
      w.filter = SearchFilter()
      w.searchText = ""
      w.closeViewSearch()
      w.browse(.all)
    } else { w.create(today: true) }
  }
  init(w: Diary, open: @escaping (Entry) -> Void) {
    self.w = w
    filters = DesktopFilters(w)
    list = LibraryRows(w: w, open: { entry in
      if !NSEvent.modifierFlags.intersection([.shift, .command]).isEmpty { w.choose(entry.id, in: w.visible) }
      else {
        if w.selecting { w.endSelection() }
        open(entry)
      }
    }, actions: { entry, close in
      let menu = DesktopActionMenu(close: close)
      if entry.trashed {
        menu.add("Restore Entry", "arrow.uturn.backward") { w.trash(entry) }
      } else {
        menu.add("No Journal", "folder", selected: entry.collectionID == nil) { w.moveEntry(entry, to: nil) }
        for group in w.catalog.groups(.journal) {
          menu.add(group.name, "book.closed", selected: entry.collectionID == group.id) { w.moveEntry(entry, to: group.id) }
        }
        menu.separator()
        menu.add("Delete", "trash", destructive: true) { w.trash(entry) }
      }
      return menu
    })
    super.init(HaruColors.surfaceBase)
    for view: NSView in [list, filters, create, done, find, selection, emptyAction] { addSubview(view) }
    create.title = "New Entry"
    create.imagePosition = .imageLeading
    create.font = .systemFont(ofSize: 13)
    find.haruTip = .init(title: "Search journal", commandID: .search)
    done.active = true
    missing.alignment = .center
    update()
  }
  required init?(coder: NSCoder) { nil }
  override var acceptsFirstResponder: Bool { true }
  override func mouseDown(with event: NSEvent) {
    if w.selecting { w.endSelection() }
    window?.makeFirstResponder(self)
  }
  @discardableResult
  func deleteSelectedEntry() -> Bool {
    guard !w.selecting, w.scope != .trash, let entry = w.item(w.selected), !entry.trashed
    else { return false }
    w.trash(entry)
    return true
  }
  override func deleteBackward(_ sender: Any?) {
    _ = deleteSelectedEntry()
  }
  override func keyDown(with event: NSEvent) {
    if event.keyCode == 51 || event.keyCode == 117,
      window?.interaction.permits(.keyboardCommand, self) == true, deleteSelectedEntry()
    {
      return
    }
    super.keyDown(with: event)
  }
  func update() {
    let rows = w.visible
    heading.stringValue = w.journalID.map { w.catalog.label($0) } ?? String(localized: "Timeline")
    find.contentTintColor = w.paletteMode == .search ? Kind.journal.tint : HaruColors.textTertiary
    filters.update(w.activeFilterLabels)
    let countText = String(localized: "\(rows.count) entries")
    count.stringValue = countText
    count.isHidden = w.selecting
    done.isHidden = !w.selecting
    selection.isHidden = !w.selecting || w.selection.isEmpty
    list.isHidden = rows.isEmpty
    list.update(rows: rows)
    let searching = !w.query.isEmpty
      || !w.viewSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let filtered = w.filter != SearchFilter() || searching
    if w.scope == .trash {
      missing.stringValue = filtered
        ? String(localized: "No matching entries")
        : String(localized: "Recently Deleted is empty")
    } else {
      missing.stringValue = filtered
        ? String(localized: "No matching entries")
        : String(localized: "No entries yet")
    }
    missing.isHidden = !rows.isEmpty
    emptyAction.isHidden = !rows.isEmpty
    let actionTitle =
      w.scope == .trash
      ? String(localized: "Back to journals")
      : (filtered ? String(localized: "Clear filters") : String(localized: "New Entry"))
    emptyAction.configure("", label: actionTitle, tint: Kind.journal.tint)
    needsLayout = true
  }
  override func layout() {
    super.layout()
    let width = max(0, min(820, bounds.width) - 48)
    let x = (bounds.width - width) / 2
    heading.frame = CGRect(x: x, y: 17, width: max(0, width - 144), height: 25)
    find.frame = CGRect(x: x + width - 134, y: 15, width: 26, height: 26)
    create.frame = CGRect(x: x + width - 104, y: 15, width: 100, height: 26)
    filters.frame = CGRect(x: x, y: 50, width: width, height: 38)
    let top: CGFloat = filters.isHidden ? 50 : 98
    count.frame = CGRect(x: x, y: top + 5, width: width, height: 16)
    done.frame = CGRect(x: x + width - 60, y: top, width: 60, height: 24)
    list.frame = CGRect(x: x, y: top + 34, width: width, height: max(0, bounds.height - top - (selection.isHidden ? 50 : 106)))
    missing.frame = CGRect(x: x, y: bounds.midY - 24, width: width, height: 26)
    emptyAction.frame = CGRect(x: bounds.midX - 70, y: bounds.midY + 14, width: 140, height: 26)
    selection.frame = CGRect(x: x, y: bounds.height - 68, width: width, height: 58)
  }
}

private final class JournalRightSidebar: DesktopSurface {
  private let w: Diary
  private let close: DesktopButton
  private var tabs: [DesktopButton] = []
  private var tab = 0
  private let card = DesktopSurface(HaruColors.surfaceBase)
  private let grid = JournalMonthPicker()
  private var entry: Entry?

  init(_ w: Diary, close: @escaping () -> Void) {
    self.w = w
    self.close = DesktopButton("sidebar.right", label: "Hide contextual sidebar", action: close)
    super.init(HaruColors.surfaceSidebar)
    self.close.active = true
    addSubview(self.close)
    card.radius = 10
    addSubview(card)
    addSubview(grid)
    grid.select = { day in
      w.day = day
      if let match = w.items.first(where: { !$0.trashed && Calendar.current.isDate($0.date, inSameDayAs: day) }) {
        w.selectEntry(match)
      }
    }
    for (i, title) in ["Details", "Calendar", "Insights"].enumerated() {
      let button = DesktopButton("", label: title) { [weak self] in
        guard let self else { return }
        self.tab = i
        self.update(self.entry)
      }
      button.font = .systemFont(ofSize: 12, weight: .medium)
      tabs.append(button)
      addSubview(button)
    }
  }
  required init?(coder: NSCoder) { nil }
  override func layout() {
    super.layout()
    for (i, button) in tabs.enumerated() { button.frame = CGRect(x: 10 + i * 78, y: 9, width: 76, height: 26) }
    close.frame = CGRect(x: bounds.width - 38, y: 9, width: 26, height: 26)
    card.frame = CGRect(x: 14, y: 58, width: 268, height: tab == 2 ? 78 : 114)
    grid.frame = CGRect(x: 14, y: 58, width: 268, height: 282)
  }
  func update(_ entry: Entry?) {
    self.entry = entry
    for (i, button) in tabs.enumerated() {
      button.active = tab == i
      button.contentTintColor = tab == i ? Kind.journal.tint : HaruColors.textSecondary
    }
    card.subviews = []
    card.isHidden = tab == 1
    grid.isHidden = tab != 1
    if tab == 1 {
      grid.marked = Set(w.items.filter { !$0.trashed }.map { Calendar.current.startOfDay(for: $0.date) })
    } else if tab == 2 {
      let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
      let recent = w.items.filter { !$0.trashed && $0.date >= cutoff }.count
      for (i, tuple) in [(w.journalCounts.total, "Total entries"), (recent, "Last 30 days")].enumerated() {
        let number = card.addDesktopLabel(String(tuple.0), size: 24, weight: .semibold)
        number.frame = CGRect(x: 12 + i * 132, y: 12, width: 114, height: 30)
        let caption = card.addDesktopLabel(tuple.1, size: 11, color: HaruColors.textSecondary)
        caption.frame = CGRect(x: 12 + i * 132, y: 46, width: 114, height: 18)
      }
    } else if let entry {
      let date = card.addDesktopLabel(entry.date.formatted(date: .complete, time: .shortened), size: 13, weight: .semibold)
      date.lineBreakMode = .byWordWrapping
      date.maximumNumberOfLines = 2
      date.frame = CGRect(x: 12, y: 12, width: 244, height: 36)
      if let stats = Writing.statistics(entry.body) {
        let count = card.addDesktopLabel("\(stats.words) words", size: 11, color: HaruColors.textSecondary)
        count.frame = CGRect(x: 12, y: 54, width: 244, height: 18)
      }
      if let id = entry.collectionID {
        let journal = card.addDesktopLabel(w.catalog.label(id), size: 11, color: HaruColors.textSecondary)
        journal.frame = CGRect(x: 12, y: 78, width: 244, height: 18)
      }
    } else {
      let hint = card.addDesktopLabel("Select a journal entry to see its details.", size: 11, color: HaruColors.textSecondary)
      hint.frame = CGRect(x: 12, y: 12, width: 244, height: 18)
    }
    needsLayout = true
  }
}

private final class JournalMonthPicker: DesktopSurface {
  private let grid = CalendarButtons.Grid(frame: .zero)
  private let month = NSDatePicker()
  var selected = Date() { didSet { month.dateValue = selected; rebuild() } }
  var marked = Set<Date>() { didSet { if marked != oldValue { rebuild() } } }
  var select: ((Date) -> Void)?
  init() {
    super.init(HaruColors.surfaceBase)
    radius = 10
    month.datePickerElements = .yearMonth
    month.datePickerStyle = .textFieldAndStepper
    month.dateValue = selected
    month.target = self
    month.action = #selector(rebuild)
    month.frame = CGRect(x: 8, y: 8, width: 150, height: 26)
    addSubview(month)
    addSubview(grid)
    for direction in [-1, 1] {
      let button = DesktopButton(direction == -1 ? "chevron.left" : "chevron.right",
        label: direction == -1 ? "Previous month" : "Next month") { [weak self] in
        guard let self, let date = Calendar.current.date(byAdding: .month, value: direction, to: self.month.dateValue) else { return }
        self.month.dateValue = date
        self.rebuild()
      }
      button.frame = CGRect(x: direction == -1 ? 196 : 226, y: 8, width: 26, height: 26)
      addSubview(button)
    }
    rebuild()
  }
  required init?(coder: NSCoder) { nil }
  override func layout() {
    super.layout()
    grid.frame = CGRect(x: 6, y: 42, width: max(0, bounds.width - 12), height: 232)
  }
  @objc private func rebuild() {
    let current = CalendarMonth(date: month.dateValue)
    let calendar = Calendar.current
    let items = current.days(fixedWeeks: true).map { day in
      CalendarButtons.Item(title: String(calendar.component(.day, from: day)),
        label: day.formatted(date: .complete, time: .omitted),
        selected: calendar.isDate(day, inSameDayAs: selected), current: calendar.isDateInToday(day),
        outside: !current.contains(day), dots: marked.contains(calendar.startOfDay(for: day)) ? 1 : 0) { [weak self] in
          self?.selected = day
          self?.select?(day)
        }
    }
    let model = CalendarButtons(columns: 7, height: 32, gap: 2, weekdays: current.orderedVeryShortWeekdaySymbols,
      names: current.orderedWeekdaySymbols, items: items)
    grid.apply(model, accent: Kind.journal.tint, fill: Kind.journal.stamp, enabled: true,
      rightToLeft: userInterfaceLayoutDirection == .rightToLeft)
  }
}

private final class JournalEditorPane: DesktopSurface {
  private let w: Diary
  private let id: UUID
  private let editor: Manuscript
  private let notice: NSView
  private let title: EntryTitleField
  private let metadata: EntryMetadataBar
  private lazy var date = DesktopButton("calendar", label: "Change entry date and time") { [weak self] in self?.editDate() }
  private lazy var restore = DesktopButton("", label: "Restore", tint: Kind.journal.tint) { [weak self] in
    guard let self, let row = self.w.item(self.id) else { return }
    self.w.trash(row)
  }
  init(w: Diary, row: Entry) {
    self.w = w
    id = row.id
    title = EntryTitleField(w: w, row: row)
    notice = DocumentRecoveryNotice(library: w, id: row.id)
    editor = Manuscript(w: w, row: row)
    metadata = EntryMetadataBar(w: w, row: row)
    super.init(HaruColors.surfaceBase)
    for view: NSView in [restore, title, date, metadata, notice, editor] { addSubview(view) }
    date.imagePosition = .imageLeading
    date.alignment = .left
    update(row)
  }
  required init?(coder: NSCoder) { nil }
  func update(_ entry: Entry) {
    let writable = !entry.trashed && !w.isReadOnly(id)
    title.field.isEditable = writable
    if title.field.currentEditor() == nil { title.field.stringValue = entry.title ?? "" }
    title.field.placeholderString = entry.date.formatted(date: .long, time: .omitted)
    date.isEnabled = writable
    date.title = entry.date.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
      + " · " + entry.date.formatted(date: .omitted, time: .shortened)
    metadata.isHidden = entry.revision == 0 && entry.body.isEmpty && !entry.hasCustomTitle
    restore.isHidden = !entry.trashed
    needsLayout = true
  }
  private func editDate() {
    guard let row = w.item(id) else { return }
    date.present { [w, id] close in
      JournalDateController(date: row.date, close: close) { newDate in
        w.update(id) { $0.date = newDate }
        w.day = newDate
      }
    }
  }
  override func layout() {
    super.layout()
    let width = max(0, min(bounds.width, 820) - 56)
    let x = (bounds.width - width) / 2
    var y: CGFloat = 20
    if !restore.isHidden { restore.frame = CGRect(x: x, y: y, width: 84, height: 26); y += 38 }
    let h = max(0, notice.intrinsicContentSize.height)
    notice.frame = CGRect(x: x, y: y, width: width, height: h)
    if h > 0 { y += h + 12 }
    title.frame = CGRect(x: x, y: y, width: width, height: 38)
    date.frame = CGRect(x: x, y: y + 48, width: width, height: 26)
    y += 84
    if !metadata.isHidden {
      metadata.frame = CGRect(x: x, y: y, width: width, height: 32)
      y += 42
    }
    editor.frame = CGRect(x: x, y: y + 6, width: width, height: max(0, bounds.height - y - 26))
  }
}

private final class JournalDateController: NSViewController {
  private let month = JournalMonthPicker()
  private let time = NSDatePicker()
  private let query = NSTextField()
  private let close: () -> Void
  private let commit: (Date) -> Void
  init(date: Date, close: @escaping () -> Void, commit: @escaping (Date) -> Void) {
    self.close = close
    self.commit = commit
    super.init(nibName: nil, bundle: nil)
    month.selected = date
    time.dateValue = date
  }
  required init?(coder: NSCoder) { nil }
  override func loadView() {
    let surface = DesktopSurface(HaruColors.surfacePopover)
    view = surface
    surface.frame.size = CGSize(width: 300, height: 414)
    preferredContentSize = surface.frame.size
    query.placeholderString = "Type a date or time…"
    query.target = self
    query.action = #selector(apply)
    query.frame = CGRect(x: 12, y: 12, width: 276, height: 24)
    surface.addSubview(query)
    for (i, preset) in HaruDatePreset.journalPresets.enumerated() {
      let button = DesktopButton("", label: preset.title, tint: Kind.journal.tint) { [weak self] in
        if let day = preset.resolve(Date(), Calendar.current) {
          self?.query.stringValue = ""
          self?.month.selected = day
        }
      }
      button.frame = CGRect(x: 12 + i * 90, y: 42, width: 86, height: 26)
      surface.addSubview(button)
    }
    month.frame = CGRect(x: 12, y: 74, width: 276, height: 276)
    month.select = { [weak self] _ in self?.query.stringValue = "" }
    surface.addSubview(month)
    time.datePickerElements = .hourMinute
    time.datePickerStyle = .textFieldAndStepper
    time.frame = CGRect(x: 12, y: 366, width: 114, height: 26)
    surface.addSubview(time)
    let save = NSButton(title: String(localized: "Apply"), target: self, action: #selector(apply))
    save.keyEquivalent = "\r"
    save.frame = CGRect(x: 198, y: 362, width: 90, height: 32)
    surface.addSubview(save)
  }
  @objc private func apply() {
    let calendar = Calendar.current
    if !query.stringValue.isEmpty {
      guard let parsed = HaruDateInputParser.parseDetailed(query.stringValue) else {
        query.textColor = HaruColors.destructive
        return
      }
      month.selected = parsed.date
      if parsed.precision == .minute { time.dateValue = parsed.date }
    }
    let parts = calendar.dateComponents([.hour, .minute], from: time.dateValue)
    if let date = calendar.date(bySettingHour: parts.hour ?? 0, minute: parts.minute ?? 0, second: 0, of: month.selected) {
      commit(date)
      close()
    }
  }
}
