#if TASKS && os(iOS)
import SwiftUI
import UIKit

/// Share identity and reuse across task collections. Each layout owns its geometry.
@MainActor final class PhoneTaskCells<Item: Hashable & Sendable> {
  private var data: UICollectionViewDiffableDataSource<Int, Item>!
  private var sections = [[Item]]()
  private var content: ((Item) -> AnyView)?
  private var environment = EnvironmentValues()

  func install(in view: UICollectionView) {
    view.backgroundColor = .clear
    view.contentInsetAdjustmentBehavior = .never
    view.keyboardDismissMode = .interactive
    view.allowsSelection = false
    let registration = UICollectionView.CellRegistration<Cell, Item> { [weak self] cell, _, item in
      self?.configure(cell, item)
    }
    data = UICollectionViewDiffableDataSource<Int, Item>(collectionView: view) { view, path, item in
      view.dequeueConfiguredReusableCell(using: registration, for: path, item: item)
    }
  }

  private func configure(_ cell: UICollectionViewCell, _ item: Item) {
    guard let content else { return }
    let root = content(item).id(item).environment(\.self, environment)
    cell.contentConfiguration = UIHostingConfiguration { root }.margins(.all, 0).minSize(height: 0)
  }

  func update(_ view: UICollectionView, sections next: [[Item]], environment: EnvironmentValues,
              content: @escaping (Item) -> AnyView) {
    self.content = content
    self.environment = environment
    if next == sections {
      for cell in view.visibleCells {
        guard let path = view.indexPath(for: cell), let item = data.itemIdentifier(for: path) else { continue }
        configure(cell, item)
      }
      return
    }
    sections = next
    var snapshot = NSDiffableDataSourceSnapshot<Int, Item>()
    for (section, items) in next.enumerated() {
      snapshot.appendSections([section])
      snapshot.appendItems(items, toSection: section)
    }
    let visible = view.indexPathsForVisibleItems.compactMap { data.itemIdentifier(for: $0) }
    snapshot.reconfigureItems(visible.filter { snapshot.indexOfItem($0) != nil })
    data.apply(snapshot, animatingDifferences: false)
  }
}

private final class Cell: UICollectionViewCell {
  override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
    let result = attributes.copy() as! UICollectionViewLayoutAttributes
    let fit = contentView.systemLayoutSizeFitting(
      CGSize(width: attributes.size.width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
    result.size.height = max(1, ceil(fit.height))
    return result
  }
}

struct PhoneBoardRows: UIViewRepresentable {
  enum Item: Hashable, Sendable { case lane(String), task(UUID), gap, empty }
  let items: [Item]
  let content: (Item) -> AnyView

  func makeCoordinator() -> PhoneTaskCells<Item> { PhoneTaskCells() }

  func makeUIView(context: Context) -> UICollectionView {
    let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(90))
    let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
    let section = NSCollectionLayoutSection(group: group)
    section.interGroupSpacing = 9
    let layout = UICollectionViewCompositionalLayout(section: section)
    let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
    context.coordinator.install(in: view)
    view.showsVerticalScrollIndicator = false
    view.isDirectionalLockEnabled = true
    return view
  }

  func updateUIView(_ view: UICollectionView, context: Context) {
    context.coordinator.update(view, sections: [items], environment: context.environment, content: content)
  }
}
#endif
