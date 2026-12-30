#if os(macOS) && (NOTES || JOURNAL)
import AppKit
import SwiftUI

/// The clip view is sampled only when navigation saves a checkpoint. Restore
/// an explicit history offset before considering a keyboard selection reveal.
@MainActor private final class LibraryViewport {
  private var visit: Int?
  private var revision: Int?
  private var selected: UUID?
  private var restore: CGFloat?
  private var reveal: UUID?

  func update(_ w: AppModel, scroll: NSScrollView) {
    w.readListOffset = { [weak scroll] in
      guard let scroll, scroll.window != nil else { return nil }
      return scroll.contentView.bounds.minY + scroll.contentInsets.top
    }
    if visit != w.visitNumber || revision != w.viewportRevision {
      restore = w.restoredOffset
      reveal = restore == nil && w.kind == .journal ? w.selected : nil
    } else if selected != w.selected && w.restoredOffset == nil {
      reveal = w.selected
    }
    visit = w.visitNumber
    revision = w.viewportRevision
    selected = w.selected
  }

  func apply(_ document: NSView, rect: (UUID) -> CGRect?) {
    guard document.visibleRect.height > 0 else { return }
    if let restore {
      document.scroll(NSPoint(x: 0, y: max(0, min(restore, document.bounds.height - document.visibleRect.height))))
    } else if let reveal, let frame = rect(reveal) {
      document.scrollToVisible(frame)
    }
    restore = nil
    reveal = nil
  }
}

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
struct LibraryRows: NSViewRepresentable {
  @ObservedObject var w: AppModel
  let rows: [Row]
  let open: (Row) -> Void
  let actions: (Row) -> AnyView

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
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
    context.coordinator.table = table
    table.dataSource = context.coordinator
    table.delegate = context.coordinator
    scroll.documentView = table
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.update(self, scroll, context.environment)
  }

  @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private enum Key: Hashable {
      case heading(String), item(UUID), more
    }
    fileprivate weak var table: NSTableView?
    private let viewport = LibraryViewport()
    private var model: LibraryRows?
    private var environment = EnvironmentValues()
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

    func update(_ next: LibraryRows, _ scroll: NSScrollView, _ env: EnvironmentValues) {
      guard let table else { return }
      let w = next.w
      let hasMore = w.hasMoreSearch || w.searchLoading
      let rebuild = model.map { !sameSnapshot($0.rows, next.rows) } ?? true
      let reset = width != scroll.contentSize.width || selectionMode != w.selecting
        || query != w.query || environment.locale != env.locale
      width = scroll.contentSize.width
      selectionMode = w.selecting
      query = w.query
      environment = env
      model = next
      viewport.update(w, scroll: scroll)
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
        replaceRows(next, table)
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

    private func replaceRows(_ value: LibraryRows, _ table: NSTableView) {
      var next = [Key]()
      let previous = keys
      titles.removeAll(keepingCapacity: true)
      items.removeAll(keepingCapacity: true)
      #if JOURNAL
      for month in value.w.timelineMonths {
        let header = Key.heading(String(month.key.timeIntervalSinceReferenceDate))
        titles[header] = month.title
        next.append(header)
        for entry in month.entries {
          items[entry.id] = entry
          next.append(.item(entry.id))
        }
      }
      #else
      let pinned = value.rows.first?.pinned == true
      var startedNotes = false
      for row in value.rows {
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
      guard let model else { return }
      host.measured = { [weak self] height in
        guard let self, height > 0, height.isFinite, height != (self.pending[key] ?? self.heights[key]) else { return }
        self.pending[key] = height
        self.schedule()
      }
      let width = table?.bounds.width ?? self.width
      switch key {
      case .item(let id):
        guard let row = items[id] else { return }
        host.configure(.record(row), model.w, environment, width: width, open: model.open, actions: model.actions)
      case .heading(let name):
        host.configure(.heading(titles[key] ?? name), model.w, environment, width: width)
      case .more:
        host.configure(.continuation, model.w, environment, width: width)
      }
    }

    // Native measurements can arrive during layout. Merge measurements once, keeping the
    // first visible row stationary even if estimates above it were corrected.
    private func schedule() {
      guard !scheduled else { return }
      scheduled = true
      DispatchQueue.main.async { [weak self] in self?.layout() }
    }

    private func layout() {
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
struct LibraryGallery: NSViewRepresentable {
  @ObservedObject var w: Notebook
  let rows: [Note]
  let actions: (Note) -> AnyView

  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    let grid = NSCollectionView()
    let layout = NSCollectionViewFlowLayout()
    layout.minimumInteritemSpacing = 10
    layout.minimumLineSpacing = 10
    grid.collectionViewLayout = layout
    grid.backgroundColors = [.clear]
    grid.isSelectable = false
    grid.register(GalleryTile.self, forItemWithIdentifier: GalleryTile.reuse)
    grid.delegate = context.coordinator
    grid.dataSource = context.coordinator
    grid.autoresizingMask = .width
    scroll.documentView = grid
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let grid = scroll.documentView as? NSCollectionView else { return }
    context.coordinator.update(self, scroll, grid, context.environment)
  }

  @MainActor final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
    private let viewport = LibraryViewport()
    private var model: LibraryGallery?
    private var environment = EnvironmentValues()
    private var width: CGFloat = 0
    private var more = false

    func update(_ next: LibraryGallery, _ scroll: NSScrollView, _ grid: NSCollectionView, _ env: EnvironmentValues) {
      let hasMore = next.w.hasMoreSearch || next.w.searchLoading
      let changed = model.map { !sameSnapshot($0.rows, next.rows) } ?? true
      let reload = more != hasMore || changed && model?.rows.map(\.id) != next.rows.map(\.id)
      more = hasMore
      model = next
      environment = env
      viewport.update(next.w, scroll: scroll)
      if reload {
        grid.reloadData()
      } else {
        for case let tile as GalleryTile in grid.visibleItems() {
          if let index = grid.indexPath(for: tile) { bind(tile, index) }
        }
      }
      if width != scroll.contentSize.width {
        width = scroll.contentSize.width
        grid.collectionViewLayout?.invalidateLayout()
      }
      DispatchQueue.main.async { [weak self, weak grid] in
        guard let self, let grid else { return }
        grid.layoutSubtreeIfNeeded()
        self.viewport.apply(grid) { id in
          guard let index = self.model?.rows.firstIndex(where: { $0.id == id }) else { return nil }
          return grid.collectionViewLayout?.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame
        }
      }
    }

    func numberOfSections(in collectionView: NSCollectionView) -> Int { more ? 2 : 1 }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
      section == 0 ? model?.rows.count ?? 0 : 1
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
      guard let model else { return }
      let w = model.w
      if path.section == 0 {
        guard model.rows.indices.contains(path.item) else { return }
        tile.face.configure(.card(model.rows[path.item]), w, environment, width: tile.view.bounds.width,
          open: { [weak w] note in
            guard let w else { return }
            w.choose(note.id, in: w.visible)
          }, actions: model.actions)
      } else {
        tile.face.configure(.continuation, w, environment, width: tile.view.bounds.width)
      }
    }
  }
}
#endif
