#if TASKS && os(iOS)
import SwiftUI
import UIKit

/// Horizontal reuse and snapping are independent of the vertical card list.
/// A column keeps its identity when moving to a new position or hiding peers.
struct PhoneBoardColumns: UIViewRepresentable {
  enum Key: Hashable { case column(String), hidden }
  let columns: [TaskBoardColumn]
  let hasHidden: Bool
  let width: CGFloat
  @Binding var first: String?
  let face: (TaskBoardColumn?) -> AnyView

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
    view.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "column")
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
    context.coordinator.update(self, in: view, environment: context.environment)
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
    private var environment = EnvironmentValues()
    private var columns: [Key: TaskBoardColumn] = [:]

    func configure(_ cell: UICollectionViewCell, _ key: Key) {
      guard let configuration else { return }
      let root = configuration.face(columns[key]).id(key).environment(\.self, environment)
      cell.contentConfiguration = UIHostingConfiguration { root }.margins(.all, 0)
    }

    func update(_ next: PhoneBoardColumns, in view: UICollectionView, environment: EnvironmentValues) {
      guard let layout = view.collectionViewLayout as? SnapLayout else { return }
      let resized = layout.width != next.width
      if resized {
        layout.width = next.width
        layout.invalidateLayout()
      }
      self.environment = environment
      configuration = next
      columns = Dictionary(uniqueKeysWithValues: next.columns.map { (Key.column($0.id), $0) })
      var ids = next.columns.map { Key.column($0.id) }
      if next.hasHidden { ids.append(.hidden) }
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
#endif
