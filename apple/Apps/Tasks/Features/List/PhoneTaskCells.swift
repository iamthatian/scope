#if TASKS && os(iOS)
import UIKit

/// Share identity and reuse across task collections. Each layout owns its geometry.
@MainActor final class PhoneTaskCells<Item: Hashable & Sendable> {
  private var data: UICollectionViewDiffableDataSource<Int, Item>!
  private var sections = [[Item]]()
  typealias Content = (Item, UIView?) -> UIView
  private var content: Content?

  func item(at path: IndexPath) -> Item? { data.itemIdentifier(for: path) }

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

  private func configure(_ cell: Cell, _ item: Item) {
    guard let content else { return }
    let view = content(item, cell.row)
    if view !== cell.row {
      cell.row?.removeFromSuperview()
      cell.contentView.addSubview(view)
      cell.row = view
    }
    cell.setNeedsLayout()
  }

  func update(_ view: UICollectionView, sections next: [[Item]], content: @escaping Content) {
    self.content = content
    if next == sections {
      for cell in view.visibleCells {
        guard let cell = cell as? Cell, let path = view.indexPath(for: cell), let item = data.itemIdentifier(for: path) else { continue }
        configure(cell, item)
      }
      view.collectionViewLayout.invalidateLayout()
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
  weak var row: UIView?

  override func layoutSubviews() {
    super.layoutSubviews()
    row?.frame = contentView.bounds
  }

  override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
    let result = attributes.copy() as! UICollectionViewLayoutAttributes
    let proposal = CGSize(width: attributes.size.width, height: .greatestFiniteMagnitude)
    result.size.height = max(1, ceil(row?.sizeThatFits(proposal).height ?? 0))
    return result
  }
}

final class PhoneTaskGap: UIView {
  var height: CGFloat = 56
  override func sizeThatFits(_ size: CGSize) -> CGSize { CGSize(width: size.width, height: height) }
  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    accessibilityElementsHidden = true
    layer.cornerRadius = 10
    backgroundColor = .tertiarySystemFill
    layer.borderWidth = 1
    layer.borderColor = UIColor.separator.cgColor
  }
  required init?(coder: NSCoder) { nil }
}

final class PhoneTaskHeader: UIView {
  let icon = UIImageView(), title = UILabel(), count = UILabel(), subtitle = UILabel(), empty = UILabel()
  let options = UIButton(type: .system), add = UIButton(type: .system)
  var addAction: (() -> Void)?
  private let stack = UIStackView()
  override init(frame: CGRect) {
    super.init(frame: frame)
    let line = UIStackView(arrangedSubviews: [icon, title, count, UIView(), options, add])
    line.spacing = 6
    line.alignment = .center
    title.numberOfLines = 2
    title.font = .preferredFont(forTextStyle: .headline)
    title.accessibilityTraits.insert(.header)
    count.font = .preferredFont(forTextStyle: .callout)
    subtitle.numberOfLines = 0
    subtitle.font = .preferredFont(forTextStyle: .caption1)
    for label in [count, subtitle, empty] {
      label.textColor = .secondaryLabel
      label.setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    empty.text = String(localized: "No tasks")
    options.setImage(UIImage(systemName: "ellipsis"), for: .normal)
    options.accessibilityLabel = String(localized: "Column options")
    options.showsMenuAsPrimaryAction = true
    add.setImage(UIImage(systemName: "plus"), for: .normal)
    add.addAction(UIAction { [weak self] _ in self?.addAction?() }, for: .touchUpInside)
    for button in [add, options] {
      button.setContentCompressionResistancePriority(.required, for: .horizontal)
      let width = button.widthAnchor.constraint(greaterThanOrEqualToConstant: 30)
      width.priority = .defaultHigh
      width.isActive = true
      button.heightAnchor.constraint(equalToConstant: 32).isActive = true
    }
    stack.axis = .vertical
    stack.spacing = 8
    [line, subtitle, empty].forEach(stack.addArrangedSubview)
    addSubview(stack)
    for view in [subtitle, empty, icon, options, add] { view.isHidden = true }
  }
  required init?(coder: NSCoder) { nil }
  override func layoutSubviews() { super.layoutSubviews(); stack.frame = bounds }
  override func sizeThatFits(_ size: CGSize) -> CGSize {
    stack.systemLayoutSizeFitting(CGSize(width: size.width, height: 0),
      withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
  }
}
#endif
