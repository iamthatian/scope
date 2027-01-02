#if os(macOS) && (NOTES || JOURNAL)
import AppKit

private func sameSnapshot(_ old: [Row], _ new: [Row]) -> Bool {
  old.count == new.count && old.withUnsafeBufferPointer { a in
    new.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress }
  }
}

private final class LibraryTable: NSTableView {
  weak var library: AppModel?
  override var acceptsFirstResponder: Bool { false }
  override func adjustScroll(_ proposedVisibleRect: NSRect) -> NSRect { proposedVisibleRect }
  override func mouseDown(with event: NSEvent) {
    if let library, library.selecting { library.endSelection() }
  }
}

/// Notes and Journal share the same row lifecycle. Section captions and
/// pagination use independent row identities so updates keep live item views.
final class LibraryRows: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
  private let w: AppModel
  let open: (Row) -> Void
  private let actions: LibraryCell.Actions
  private var rows = [Row]()

  init(w: AppModel, open: @escaping (Row) -> Void, actions: @escaping LibraryCell.Actions) {
    self.w = w
    self.open = open
    self.actions = actions
    super.init(frame: .zero)
    hasVerticalScroller = true
    autohidesScrollers = true
    drawsBackground = false
    let table = LibraryTable()
    table.library = w
    table.headerView = nil
    table.style = .plain
    table.backgroundColor = .clear
    table.selectionHighlightStyle = .none
    table.intercellSpacing = .zero
    table.usesAutomaticRowHeights = false
    table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    table.addTableColumn(NSTableColumn(identifier: .init("library")))
    table.autoresizingMask = .width
    self.table = table
    table.dataSource = self
    table.delegate = self
    documentView = table
  }
  required init?(coder: NSCoder) { nil }

  override func setFrameSize(_ size: NSSize) {
    let changed = size.width != frame.width
    super.setFrameSize(size)
    if changed, documentView != nil { update(rows: rows) }
  }

  private enum Key: Hashable {
    case heading(String), item(UUID), more
  }
  private weak var table: NSTableView?
  private let viewport = LibraryViewport()
  private var locale = Locale.current
  private var keys = [Key]()
  private var indices = [Key: Int]()
  private var items = [UUID: Row]()
  private var titles = [Key: String]()
  private var heights = [Key: CGFloat]()
  private var pending = [Key: CGFloat]()
  private var scheduled = false
  private var more = false
  private var width: CGFloat = 0
  private var selectionMode = false
  private var query = ""

  func update(rows next: [Row]) {
    guard let table else { return }
    let hasMore = w.hasMoreSearch || w.searchLoading
    let rebuild = !sameSnapshot(rows, next)
    let reset = width != contentSize.width || selectionMode != w.selecting
      || query != w.query || locale != .current
    width = contentSize.width
    selectionMode = w.selecting
    query = w.query
    locale = .current
    rows = next
    viewport.update(w, scroll: self)
    if reset {
      // Visible hosts report only changes. Retain their known values when
      // the new width gives exactly the same wrapping as the old width.
      let range = table.rows(in: table.visibleRect)
      let visible = Set(keys.indices.filter { NSLocationInRange($0, range) }.map { keys[$0] })
      heights = heights.filter { visible.contains($0.key) }
      pending = pending.filter { visible.contains($0.key) }
    }
    if rebuild || more != hasMore || reset {
      more = hasMore
      replaceRows(table)
    }
    if reset && !keys.isEmpty {
      table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: keys.indices))
    }
    table.enumerateAvailableRowViews { row, index in
      if self.keys.indices.contains(index), let host = row.view(atColumn: 0) as? LibraryCell {
        self.bind(host, self.keys[index])
      }
    }
    schedule()
  }

  private func replaceRows(_ table: NSTableView) {
    var next = [Key]()
    let previous = keys
    titles.removeAll(keepingCapacity: true)
    items.removeAll(keepingCapacity: true)
    #if JOURNAL
    for month in w.timelineMonths {
      let header = Key.heading(String(month.key.timeIntervalSinceReferenceDate))
      titles[header] = month.title
      next.append(header)
      for entry in month.entries {
        items[entry.id] = entry
        next.append(.item(entry.id))
      }
    }
    #else
    let pinned = rows.first?.pinned == true
    var startedNotes = false
    for row in rows {
      if pinned && next.isEmpty { next.append(.heading("Pinned")) }
      if pinned && !row.pinned && !startedNotes {
        startedNotes = true
        next.append(.heading("Notes"))
      }
      items[row.id] = row
      next.append(.item(row.id))
    }
    #endif
    if more { next.append(.more) }
    guard previous != next else { return }
    let visible = table.rows(in: table.visibleRect).location
    let anchor = previous.indices.contains(visible) ? previous[visible] : nil
    let offset = anchor == nil ? 0 : table.visibleRect.minY - table.rect(ofRow: visible).minY
    keys = next
    indices = Dictionary(uniqueKeysWithValues: next.enumerated().map { ($1, $0) })
    let live = Set(next)
    heights = heights.filter { live.contains($0.key) }
    pending = pending.filter { live.contains($0.key) }
    let old = Set(previous)
    let retained = next.filter(old.contains)
    if previous.isEmpty || retained.isEmpty || retained != previous.filter(live.contains) {
      table.reloadData()
    } else {
      let removed = IndexSet(previous.indices.filter { !live.contains(previous[$0]) })
      let inserted = IndexSet(next.indices.filter { !old.contains(next[$0]) })
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0
        table.beginUpdates()
        table.removeRows(at: removed, withAnimation: [])
        table.insertRows(at: inserted, withAnimation: [])
        table.endUpdates()
      }
    }
    if let anchor, let index = next.firstIndex(of: anchor) {
      table.scroll(NSPoint(x: 0, y: table.rect(ofRow: index).minY + offset))
    }
  }

  func numberOfRows(in tableView: NSTableView) -> Int { keys.count }
  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
    guard keys.indices.contains(row) else { return 90 }
    let key = keys[row]
    if let measured = heights[key] { return measured }
    switch key {
    case .heading: return 30
    case .item: return 90
    case .more: return 40
    }
  }

  func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
    guard keys.indices.contains(row) else { return nil }
    let id = NSUserInterfaceItemIdentifier("library-row")
    let host = tableView.makeView(withIdentifier: id, owner: self) as? LibraryCell
      ?? LibraryCell()
    host.identifier = id
    bind(host, keys[row])
    return host
  }

  private func bind(_ host: LibraryCell, _ key: Key) {
    host.measured = { [weak self] height in
      guard let self, height > 0, height.isFinite, height != (self.pending[key] ?? self.heights[key]) else { return }
      self.pending[key] = height
      self.schedule()
    }
    let width = table?.bounds.width ?? self.width
    switch key {
    case .item(let id):
      guard let row = items[id] else { return }
      host.configure(.record(row), w, width: width, open: open, actions: actions)
    case .heading(let name):
      host.configure(.heading(titles[key] ?? name), w, width: width)
    case .more:
      host.configure(.continuation, w, width: width)
    }
  }

  // Native measurements can arrive during layout. Merge measurements once, keeping the
  // first visible row stationary even if estimates above it were corrected.
  private func schedule() {
    guard !scheduled else { return }
    scheduled = true
    DispatchQueue.main.async { [weak self] in self?.applyMeasurements() }
  }

  private func applyMeasurements() {
    scheduled = false
    guard let table else { return }
    if !pending.isEmpty {
      let first = table.rows(in: table.visibleRect).location
      let offset = keys.indices.contains(first) ? table.visibleRect.minY - table.rect(ofRow: first).minY : nil
      let changes = IndexSet(pending.keys.compactMap { indices[$0] })
      heights.merge(pending) { _, new in new }
      pending.removeAll(keepingCapacity: true)
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0
        table.noteHeightOfRows(withIndexesChanged: changes)
      }
      if let offset { table.scroll(NSPoint(x: 0, y: table.rect(ofRow: first).minY + offset)) }
    }
    viewport.apply(table) { id in
      self.indices[.item(id)].map { table.rect(ofRow: $0) }
    }
  }
}
#endif

#if os(macOS) && NOTES
private final class GalleryTile: NSCollectionViewItem {
  static let reuse = NSUserInterfaceItemIdentifier("gallery-note")
  let face = LibraryCell()
  override func loadView() {
    view = face
  }
}

/// Match the adaptive 138-point grid and reuse visible cards.
final class LibraryGallery: NSScrollView, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
  private let w: Notebook
  private let actions: LibraryCell.Actions
  private var rows = [Note]()

  init(w: Notebook, actions: @escaping LibraryCell.Actions) {
    self.w = w
    self.actions = actions
    super.init(frame: .zero)
    hasVerticalScroller = true
    autohidesScrollers = true
    drawsBackground = false
    let grid = NSCollectionView()
    let layout = NSCollectionViewFlowLayout()
    layout.minimumInteritemSpacing = 10
    layout.minimumLineSpacing = 10
    grid.collectionViewLayout = layout
    grid.backgroundColors = [.clear]
    grid.isSelectable = false
    grid.register(GalleryTile.self, forItemWithIdentifier: GalleryTile.reuse)
    grid.delegate = self
    grid.dataSource = self
    grid.autoresizingMask = .width
    documentView = grid
  }
  required init?(coder: NSCoder) { nil }

  override func setFrameSize(_ size: NSSize) {
    let changed = size.width != frame.width
    super.setFrameSize(size)
    if changed, documentView != nil { update(rows: rows) }
  }

  private let viewport = LibraryViewport()
  private var width: CGFloat = 0
  private var more = false

  func update(rows next: [Note]) {
    guard let grid = documentView as? NSCollectionView else { return }
    let hasMore = w.hasMoreSearch || w.searchLoading
    let changed = !sameSnapshot(rows, next)
    let reload = more != hasMore || changed && rows.map(\.id) != next.map(\.id)
    more = hasMore
    rows = next
    viewport.update(w, scroll: self)
    if reload {
      grid.reloadData()
    } else {
      for case let tile as GalleryTile in grid.visibleItems() {
        if let index = grid.indexPath(for: tile) { bind(tile, index) }
      }
    }
    if width != contentSize.width {
      width = contentSize.width
      grid.collectionViewLayout?.invalidateLayout()
    }
    DispatchQueue.main.async { [weak self, weak grid] in
      guard let self, let grid else { return }
      grid.layoutSubtreeIfNeeded()
      self.viewport.apply(grid) { id in
        guard let index = self.rows.firstIndex(where: { $0.id == id }) else { return nil }
        return grid.collectionViewLayout?.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame
      }
    }
  }

  func numberOfSections(in collectionView: NSCollectionView) -> Int { more ? 2 : 1 }
  func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
    section == 0 ? rows.count : 1
  }
  func collectionView(_ grid: NSCollectionView, layout: NSCollectionViewLayout, sizeForItemAt path: IndexPath) -> NSSize {
    let available = max(1, grid.enclosingScrollView?.contentSize.width ?? grid.bounds.width)
    if path.section > 0 { return NSSize(width: available, height: 40) }
    let count = floor((available + 10) / 148)
    let itemWidth = (available + 10) / max(1, count) - 10
    return NSSize(width: floor(itemWidth * 2) / 2, height: 160)
  }
  func collectionView(_ grid: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
    let tile = grid.makeItem(withIdentifier: GalleryTile.reuse, for: indexPath) as! GalleryTile
    bind(tile, indexPath)
    return tile
  }
  private func bind(_ tile: GalleryTile, _ path: IndexPath) {
    if path.section == 0 {
      guard rows.indices.contains(path.item) else { return }
      tile.face.configure(.card(rows[path.item]), w, width: tile.view.bounds.width,
        open: { [weak w] note in
          guard let w else { return }
          w.choose(note.id, in: w.visible)
        }, actions: actions)
    } else {
      tile.face.configure(.continuation, w, width: tile.view.bounds.width)
    }
  }
}
#endif
