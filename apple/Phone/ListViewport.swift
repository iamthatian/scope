import SwiftUI
import UIKit

/// UIKit owns the scrolling, reuse, swipes and the point-in-time navigation
/// checkpoint. Build the app-specific controls only for displayed cells.
struct PhoneListViewport: UIViewRepresentable {
  enum ID: Hashable {
    case heading, filters, titleEditor, controls, empty, continuation
    case record(String, UUID)
    #if JOURNAL
      case month(Date, String)
    #endif
    #if TASKS
      case header(String), habit(String?, String), remainder
    #endif
  }

  struct Item {
    let id: ID
    let content: (() -> AnyView)?
    #if TASKS
      var group: PhoneTaskGroup?
      init(_ id: ID, group: PhoneTaskGroup) {
        self.init(id)
        self.group = group
      }
    #endif
    init(_ id: ID) { self.id = id; self.content = nil }
    init<Content: View>(_ id: ID, @ViewBuilder content: @escaping () -> Content) {
      self.id = id
      self.content = { AnyView(content()) }
    }
  }

  let library: AppModel
  let gallery: Bool
  let top: [Item]
  let rows: [Item]
  let tail: [Item]
  let refresh: () async -> Void
  let open: (UUID) -> Void
  let menu: (Row, Binding<Bool>) -> AnyView

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIView(context: Context) -> UICollectionView {
    let source = context.coordinator
    let collection = UICollectionView(frame: .zero, collectionViewLayout: source.layout(gallery))
    collection.backgroundColor = .clear
    collection.alwaysBounceVertical = true
    collection.keyboardDismissMode = .interactive
    collection.allowsSelection = false
    collection.register(UICollectionViewListCell.self, forCellWithReuseIdentifier: "row")
    #if JOURNAL
    collection.register(UICollectionViewListCell.self, forCellWithReuseIdentifier: "month")
    #endif
    collection.register(PhoneRecordCell.self, forCellWithReuseIdentifier: "record")
    collection.register(PhoneSupplementCell.self, forCellWithReuseIdentifier: "supplement")
    let control = UIRefreshControl()
    control.addTarget(source, action: #selector(Coordinator.refresh(_:)), for: .valueChanged)
    collection.refreshControl = control
    source.data = UICollectionViewDiffableDataSource<Int, ID>(collectionView: collection) {
      [weak source] collection, indexPath, id in
      guard let source else { return nil }
      let card = indexPath.section == 1 && source.gallery
      let reuse: String
      switch id {
      case .record: reuse = "record"
      #if JOURNAL
      case .month: reuse = "month"
      #endif
      case .continuation: reuse = "supplement"
      #if TASKS
        case .header, .habit, .remainder: reuse = "supplement"
      #endif
      default: reuse = "row"
      }
      let cell = collection.dequeueReusableCell(withReuseIdentifier: reuse, for: indexPath)
      cell.automaticallyUpdatesContentConfiguration = false
      source.configure(cell, id: id, card: card)
      return cell
    }
    return collection
  }

  func updateUIView(_ collection: UICollectionView, context: Context) {
    context.coordinator.update(collection, self, environment: context.environment)
  }

  @MainActor final class Coordinator: NSObject {
    var data: UICollectionViewDiffableDataSource<Int, ID>!
    var gallery = false
    private var auxiliary: [ID: Item] = [:]
    private var identifiers: [[ID]] = []
    private var environment = EnvironmentValues()
    private weak var library: AppModel?
    private var refreshAction: (() async -> Void)?
    private var visit: Int?
    private var open: ((UUID) -> Void)?
    private var menu: ((Row, Binding<Bool>) -> AnyView)?

    @objc func refresh(_ control: UIRefreshControl) {
      Task { [weak control] in
        await refreshAction?()
        control?.endRefreshing()
      }
    }

    func layout(_ cards: Bool) -> UICollectionViewLayout {
      UICollectionViewCompositionalLayout { [weak self] index, env in
        if cards && index == 1 {
          let width = env.container.effectiveContentSize.width - 32
          let count = max(1, Int((width + 10) / 148))
          let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(160))
          // An estimated-height item still needs its own measured width.
          // Reusing the full group width lets a self-sizing cell spill into
          // the adjacent column during layout invalidation.
          let column = max(1, (width - CGFloat(count - 1) * 10) / CGFloat(count))
          let item = NSCollectionLayoutItem(layoutSize: .init(
            widthDimension: .absolute(column), heightDimension: .estimated(160)))
          let group = NSCollectionLayoutGroup.horizontal(layoutSize: size,
            subitems: Array(repeating: item, count: count))
          group.interItemSpacing = .fixed(10)
          let section = NSCollectionLayoutSection(group: group)
          section.interGroupSpacing = 10
          section.contentInsets = .init(top: 8, leading: 16, bottom: 8, trailing: 16)
          return section
        }
        var config = UICollectionLayoutListConfiguration(appearance: .plain)
        config.backgroundColor = .clear
        config.showsSeparators = index != 0
        if index == 1 {
          config.leadingSwipeActionsConfigurationProvider = { [weak self] path in self?.swipe(path, leading: true) }
          config.trailingSwipeActionsConfigurationProvider = { [weak self] path in self?.swipe(path, leading: false) }
        }
        return .list(using: config, layoutEnvironment: env)
      }
    }

    private func swipe(_ path: IndexPath, leading: Bool) -> UISwipeActionsConfiguration? {
      guard let library, case .record(_, let id) = data.itemIdentifier(for: path),
        let row = library.item(id), !(leading && row.trashed) else { return nil }
      let label = leading
        ? (library.selection.contains(id) ? String(localized: "Deselect") : String(localized: "Select"))
        : (row.trashed ? String(localized: "Restore") : String(localized: "Trash"))
      let action = UIContextualAction(style: .normal, title: label) { [weak library] _, _, done in
        guard let library, let current = library.item(id), current.trashed == row.trashed else {
          done(false)
          return
        }
        if leading { library.toggleSelection(id, in: library.visible) }
        else { library.trash(current) }
        done(true)
      }
      action.image = UIImage(systemName: leading ? "checkmark.square" : (row.trashed ? "arrow.uturn.backward" : "trash"))
      action.backgroundColor = UIColor(leading ? library.kind.tint : (row.trashed ? HaruColors.statusDone : HaruColors.destructive))
      let config = UISwipeActionsConfiguration(actions: [action])
      config.performsFirstActionWithFullSwipe = leading
      return config
    }

    func configure(_ cell: UICollectionViewCell, id: ID, card: Bool) {
      guard let library else { return }
      #if JOURNAL
      if case .month(_, let title) = id {
        var header = UIListContentConfiguration.groupedHeader()
        header.text = title
        header.textProperties.font = .preferredFont(forTextStyle: .headline)
        header.textProperties.transform = .none
        cell.backgroundConfiguration = .clear()
        cell.contentConfiguration = header
        cell.isAccessibilityElement = true
        cell.accessibilityTraits = .header
        cell.accessibilityLabel = title
        return
      }
      #endif
      if let cell = cell as? PhoneRecordCell, case .record(_, let uuid) = id,
        let row = library.item(uuid) {
        cell.bind(library, row: row, card: card, environment: environment, open: open, menu: menu)
      } else if let cell = cell as? PhoneSupplementCell {
        if id == .continuation { cell.continuation(library) }
        #if TASKS
          if let group = auxiliary[id]?.group { cell.bind(group, library, environment) }
        #endif
      } else if let content = auxiliary[id]?.content {
        let root = content().id(id).environment(\.self, environment)
        var vertical: CGFloat = 8
        if #available(iOS 26, *) { vertical = 15 }
        cell.backgroundConfiguration = .clear()
        cell.contentConfiguration = UIHostingConfiguration { root.frame(maxWidth: .infinity, alignment: .leading) }
          .margins(.horizontal, 16)
          .margins(.vertical, vertical)
          .minSize(height: 44)
      }
    }

    func update(_ collection: UICollectionView, _ value: PhoneListViewport, environment: EnvironmentValues) {
      let w = value.library
      let restore = library !== w || visit != w.visitNumber || w.restoredOffset != nil
      library = w
      visit = w.visitNumber
      refreshAction = value.refresh
      open = value.open
      menu = value.menu
      self.environment = environment
      let sections = [value.top, value.rows, value.tail]
      // Only section controls and other non-record elements need closures.
      auxiliary.removeAll(keepingCapacity: true)
      for item in sections.joined() {
        if case .record = item.id { continue }
        auxiliary[item.id] = item
      }
      let next = sections.map { $0.map(\.id) }
      let switched = gallery != value.gallery
      gallery = value.gallery
      if switched { collection.setCollectionViewLayout(layout(gallery), animated: false) }
      if switched || identifiers != next {
        var snapshot = NSDiffableDataSourceSnapshot<Int, ID>()
        for (index, ids) in next.enumerated() {
          snapshot.appendSections([index])
          snapshot.appendItems(ids, toSection: index)
        }
        if switched || identifiers.isEmpty {
          data.applySnapshotUsingReloadData(snapshot)
        } else {
          let visible = collection.indexPathsForVisibleItems.compactMap { data.itemIdentifier(for: $0) }
          snapshot.reconfigureItems(visible.filter { snapshot.indexOfItem($0) != nil })
          data.apply(snapshot, animatingDifferences: false)
        }
        identifiers = next
      } else {
        // A selection, button state or presentation update is not a list
        // mutation. Avoid rebuilding and applying a diffable snapshot.
        for cell in collection.visibleCells {
          guard let path = collection.indexPath(for: cell), let id = data.itemIdentifier(for: path) else { continue }
          configure(cell, id: id, card: gallery && path.section == 1)
        }
      }
      w.readListOffset = { [weak collection] in
        guard let collection, collection.window != nil else { return nil }
        return collection.contentOffset.y + collection.adjustedContentInset.top
      }
      guard restore, let offset = w.takeListOffset() else { return }
      let target = w.visitNumber
      DispatchQueue.main.async { [weak collection, weak w] in
        guard let collection, w?.visitNumber == target, !collection.isDragging else { return }
        collection.layoutIfNeeded()
        let top = -collection.adjustedContentInset.top
        let bottom = collection.contentSize.height - collection.bounds.height + collection.adjustedContentInset.bottom
        collection.setContentOffset(CGPoint(x: 0, y: max(top, min(bottom, offset + top))), animated: false)
      }
    }
  }
}
