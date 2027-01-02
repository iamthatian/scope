#if TASKS && os(iOS)
import SwiftUI
import UIKit

/// Horizontal reuse and snapping are independent of the vertical card list.
/// A column keeps its identity when moving to a new position or hiding peers.
struct PhoneBoardColumns: UIViewRepresentable {
  enum Key: Hashable { case column(String), hidden }
  let columns: [TaskBoardColumn]
  let concealed: [TaskBoardColumn]
  let width: CGFloat
  @Binding var first: String?
  let board: TaskBoard
  let expanded: Bool
  let destination: TaskDropDestination?
  let suppressed: Set<UUID>

  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeUIView(context: Context) -> UICollectionView {
    let layout = SnapLayout()
    layout.scrollDirection = .horizontal
    layout.minimumLineSpacing = 12
    layout.minimumInteritemSpacing = 0
    let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
    view.decelerationRate = .fast
    view.backgroundColor = .clear
    view.allowsSelection = false
    view.isDirectionalLockEnabled = true
    view.contentInsetAdjustmentBehavior = .never
    view.delegate = context.coordinator
    view.register(BoardColumnCell.self, forCellWithReuseIdentifier: "column")
    let source = context.coordinator
    source.data = UICollectionViewDiffableDataSource<Int, Key>(collectionView: view) {
      [weak source] view, path, key in
      let cell = view.dequeueReusableCell(withReuseIdentifier: "column", for: path)
      source?.configure(cell, key)
      return cell
    }
    return view
  }

  func updateUIView(_ view: UICollectionView, context: Context) {
    view.semanticContentAttribute = context.environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
    context.coordinator.update(self, in: view, enabled: context.environment.isEnabled,
      tips: context.environment.haruTooltipCoordinator)
  }

  private final class SnapLayout: UICollectionViewFlowLayout {
    var width: CGFloat = 1
    override var flipsHorizontallyInOppositeLayoutDirection: Bool { true }

    override func prepare() {
      if let collectionView {
        let size = CGSize(width: width, height: max(1, collectionView.bounds.height))
        if itemSize != size { itemSize = size }
      }
      super.prepare()
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
      collectionView?.bounds.size != newBounds.size
    }

    override func targetContentOffset(forProposedContentOffset proposed: CGPoint,
      withScrollingVelocity velocity: CGPoint) -> CGPoint {
      guard let collectionView else { return proposed }
      let step = width + minimumLineSpacing
      let right = max(0, collectionViewContentSize.width - collectionView.bounds.width)
      let rtl = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft
      let x = rtl ? right - proposed.x : proposed.x
      let nearest = min(right, max(0, (x / step).rounded() * step))
      return CGPoint(x: rtl ? right - nearest : nearest, y: proposed.y)
    }
  }

  @MainActor final class Coordinator: NSObject, UICollectionViewDelegate {
    var data: UICollectionViewDiffableDataSource<Int, Key>!
    private var configuration: PhoneBoardColumns?
    private var enabled = true
    private weak var tips: TooltipCoordinator?
    private var columns: [Key: TaskBoardColumn] = [:]

    func configure(_ cell: UICollectionViewCell, _ key: Key) {
      guard let configuration, let cell = cell as? BoardColumnCell else { return }
      cell.configure(configuration, columns[key], enabled: enabled, tips: tips)
    }

    func update(_ next: PhoneBoardColumns, in view: UICollectionView, enabled: Bool, tips: TooltipCoordinator?) {
      guard let layout = view.collectionViewLayout as? SnapLayout else { return }
      let resized = layout.width != next.width
      if resized {
        layout.width = next.width
        layout.invalidateLayout()
      }
      self.enabled = enabled
      self.tips = tips
      configuration = next
      columns = Dictionary(uniqueKeysWithValues: next.columns.map { (Key.column($0.id), $0) })
      var ids = next.columns.map { Key.column($0.id) }
      if !next.concealed.isEmpty { ids.append(.hidden) }
      let changed = data.snapshot().itemIdentifiers != ids
      if changed {
        var snapshot = NSDiffableDataSourceSnapshot<Int, Key>()
        snapshot.appendSections([0])
        snapshot.appendItems(ids)
        data.apply(snapshot, animatingDifferences: false)
      }
      for cell in view.visibleCells {
        if let path = view.indexPath(for: cell), let key = data.itemIdentifier(for: path) {
          configure(cell, key)
        }
      }
      guard let first = next.first, let path = data.indexPath(for: .column(first)),
        !view.isDragging, !view.isDecelerating,
        changed || resized || first != revealed else { return }
      revealed = first
      DispatchQueue.main.async { [weak view, weak self] in
        guard let view, self?.data.itemIdentifier(for: path) == .column(first),
          self?.revealed == first, !view.isDragging else { return }
        let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        view.scrollToItem(at: path, at: rtl ? .right : .left, animated: false)
      }
    }

    private var revealed: String?
    private func remember(_ scroll: UIScrollView) {
      guard let view = scroll as? UICollectionView else { return }
      let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
      let edge = rtl ? view.bounds.maxX : view.bounds.minX
      let leading = view.visibleCells.min {
        let left = rtl ? $0.frame.maxX : $0.frame.minX
        let right = rtl ? $1.frame.maxX : $1.frame.minX
        return abs(left - edge) < abs(right - edge)
      }
      guard let leading, let path = view.indexPath(for: leading),
        case .column(let id) = data.itemIdentifier(for: path) else { return }
      revealed = id
      configuration?.first = id
    }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { remember(scrollView) }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
      if !decelerate { remember(scrollView) }
    }
  }
}

private final class BoardColumnCell: UICollectionViewCell, UIDropInteractionDelegate {
  enum Item: Hashable, Sendable {
    case lane(String), task(UUID), gap, concealed(String)
  }
  private let header = PhoneTaskHeader()
  private let rows = PhoneTaskCells<Item>()
  private let list: UICollectionView
  private var board: TaskBoard?
  private var column: TaskBoardColumn?
  private var identity: PhoneBoardColumns.Key?

  override init(frame: CGRect) {
    let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(90))
    let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
    let section = NSCollectionLayoutSection(group: group)
    section.interGroupSpacing = 9
    list = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout(section: section))
    super.init(frame: frame)
    contentView.layer.cornerRadius = 12
    contentView.clipsToBounds = true
    contentView.addSubview(header)
    contentView.addSubview(list)
    rows.install(in: list)
    list.showsVerticalScrollIndicator = false
    list.isDirectionalLockEnabled = true
    contentView.addInteraction(UIDropInteraction(delegate: self))
  }
  required init?(coder: NSCoder) { nil }

  override func layoutSubviews() {
    super.layoutSubviews()
    let width = max(1, contentView.bounds.width - 20)
    let height = header.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
    header.frame = CGRect(x: 10, y: 10, width: width, height: max(32, height))
    let top = header.frame.maxY + 12
    list.frame = CGRect(x: 10, y: top, width: width, height: max(0, contentView.bounds.height - top - 10))
  }

  func configure(_ configuration: PhoneBoardColumns, _ column: TaskBoardColumn?, enabled: Bool, tips: TooltipCoordinator?) {
    let board = configuration.board
    let w = board.w
    let key = column.map { PhoneBoardColumns.Key.column($0.id) } ?? .hidden
    if identity != key { list.contentOffset = .zero }
    identity = key
    self.board = board
    self.column = column
    setNeedsLayout()
    header.title.text = column?.title ?? String(localized: "Hidden columns")
    header.options.isHidden = column == nil
    header.options.menu = nil
    header.icon.isHidden = column?.stage == nil
    header.icon.image = column?.stage.flatMap { UIImage(systemName: $0.symbol) }
    header.icon.tintColor = column?.stage.map { HaruPaletteColor(rawValue: $0.color.lowercased())?.nativeColor ?? HaruColors.nativeAccent }
    contentView.backgroundColor = column == nil ? .clear : UIColor.label.withAlphaComponent(0.025)
    guard let column else {
      let hidden = configuration.concealed
      header.count.text = hidden.count.formatted()
      header.add.isHidden = false
      header.add.accessibilityLabel = String(localized: "Hidden columns")
      header.add.setImage(UIImage(systemName: configuration.expanded ? "chevron.down" : "chevron.forward"), for: .normal)
      header.addAction = { board.expandedHiddenColumns.toggle() }
      let items = configuration.expanded ? hidden.map { Item.concealed($0.id) } : []
      rows.update(list, sections: [items]) { item, _ in
        guard case .concealed(let id) = item, let target = hidden.first(where: { $0.id == id }) else { return UIView() }
        var style = UIButton.Configuration.gray()
        style.title = target.title + "  " + (board.cards[id]?.count ?? 0).formatted()
        style.image = UIImage(systemName: "eye")
        style.imagePadding = 8
        style.contentInsets = .init(top: 10, leading: 10, bottom: 10, trailing: 10)
        let button = UIButton(configuration: style, primaryAction: UIAction { _ in
          w.hiddenBoardColumnIDs.remove(id)
          board.firstColumn = id
        })
        button.accessibilityHint = String(localized: "Show column")
        return button
      }
      return
    }
    let cards = board.cards[column.id] ?? []
    header.count.text = cards.count.formatted()
    header.options.menu = UIMenu(children: [
      UIAction(title: String(localized: "Hide column"), image: UIImage(systemName: "eye.slash")) { _ in
        w.hiddenBoardColumnIDs.insert(column.id)
        board.expandedHiddenColumns = true
      }
    ])
    let stages = w.currentProject.map { w.catalog.effectiveStages(for: $0.id) } ?? Stage.standard
    header.add.isHidden = !w.canCapture || ["done", "canceled"].contains(column.stage?.category ?? "")
      || (column.stage != nil && !stages.contains(where: { $0.id == column.id }))
    header.add.setImage(UIImage(systemName: "plus"), for: .normal)
    header.add.accessibilityLabel = "Add to " + column.title
    header.addAction = { w.openComposer(board.columnContext(column)) }

    let lane = board.lanes
    let groups = Dictionary(grouping: cards) { slot -> String in
      switch lane {
      case "Priority": return ["No priority", "Low", "Medium", "High"][slot.task.priority ?? 0]
      case "Project": return slot.task.collectionID.map { w.catalog.label($0) } ?? "Inbox"
      default: return ""
      }
    }
    let destination = configuration.destination?.containerID == column.id ? configuration.destination : nil
    var items = [Item]()
    var positions = [UUID: (String, Int)]()
    for name in groups.keys.sorted() {
      if !name.isEmpty { items.append(.lane(name)) }
      for (index, slot) in (groups[name] ?? []).enumerated() {
        positions[slot.id] = (name, index)
        if destination?.beforeID == slot.id { items.append(.gap) }
        items.append(.task(slot.id))
        if destination?.beforeID == nil && destination?.afterID == slot.id { items.append(.gap) }
      }
    }
    if let destination, destination.anchorID == nil { items.append(.gap) }
    let properties = w.boardProperties
    rows.update(list, sections: [items]) { item, reused in
      switch item {
      case .lane(let name):
        let label = reused as? UILabel ?? UILabel()
        label.font = .preferredFont(forTextStyle: .caption1)
        label.textColor = .secondaryLabel
        label.text = name
        label.accessibilityTraits = .header
        return label
      case .gap:
        let gap = reused as? PhoneTaskGap ?? PhoneTaskGap()
        gap.height = max(56, DragSessionCoordinator.shared.draggedItemHeight ?? 64)
        return gap
      case .task(let id):
        guard let (name, index) = positions[id], let group = groups[name] else { return UIView() }
        let row = group[index].task
        let card = reused as? PhoneBoardCard ?? PhoneBoardCard()
        let source = TaskInlineProperties(w: w, row: row, properties: properties, columnStage: column.stage)
        card.update(source, enabled: enabled, tips: tips) { board.open(row) }
        card.scope = board.dragScope
        card.dragRows = { [row] }
        card.menu = { board.menu(row, within: group, column: column) }
        card.suppressed = configuration.suppressed.contains(id)
        if !card.suppressed { card.alpha = row.completed != nil || row.canceled != nil ? 0.62 : 1 }
        return card
      case .concealed: return UIView()
      }
    }
  }

  func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
    column != nil && (session.canLoadObjects(ofClass: NSString.self) || session.canLoadObjects(ofClass: NSURL.self))
  }
  func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
    let drag = DragSessionCoordinator.shared
    guard let board, let column, drag.activeTaskIDs.isEmpty || board.w.boardCanMove(drag.activeTaskIDs, column: column)
    else { clearTarget(); return UIDropProposal(operation: .forbidden) }
    var before: UUID?
    if let path = list.indexPathForItem(at: session.location(in: list)) {
      switch rows.item(at: path) {
      case .task(let id) where !drag.activeTaskIDSet.contains(id): before = id
      case .gap: before = board.dropDestination?.beforeID
      default: break
      }
    }
    let next = board.boardDestination(column, beforeCardID: before)
    if next != board.dropDestination { board.dropDestination = next }
    return UIDropProposal(operation: session.localDragSession == nil ? .copy : .move)
  }

  private func clearTarget() {
    if let board, let column, board.dropDestination?.containerID == column.id { board.dropDestination = nil }
  }
  func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) { clearTarget() }
  func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) { clearTarget() }

  func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
    guard let board, let column else { return }
    let destination = board.dropDestination
    if let payload = DragSessionCoordinator.shared.localPayload {
      _ = board.commitBoardDrop([payload], to: destination, column: column)
    } else {
      SpatialStringDropDelegate.load(session.items.map(\.itemProvider)) { strings in
        let committed = board.commitBoardDrop(strings, to: destination, column: column)
        DragSessionCoordinator.shared.endDrag(committed: committed)
      }
    }
    clearTarget()
  }
}
#endif
