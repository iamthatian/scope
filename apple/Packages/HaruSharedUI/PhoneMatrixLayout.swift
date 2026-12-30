#if TASKS && os(iOS)
import UIKit

/// Each band starts below the taller quadrant above it. Only visible rows need
/// layout attributes. Heights start as estimates and follow cell measurements.
final class PhoneMatrixLayout: UICollectionViewLayout {
  private static let paper = "quadrant"
  private var size = CGSize.zero
  private var rows = [[CGRect]]()
  private var heights = [IndexPath: CGFloat]()
  private(set) var quadrants = [CGRect]()
  var columns = 2
  var compact = false
  var highlighted: Int?
  var paperColor = UIColor.secondarySystemBackground
  var borderColor = UIColor.separator
  var accent = UIColor.systemBlue

  override init() {
    super.init()
    register(Quadrant.self, forDecorationViewOfKind: Self.paper)
  }
  required init?(coder: NSCoder) { nil }

  func resetMeasurements() {
    heights.removeAll(keepingCapacity: true)
    invalidateLayout()
  }

  override func prepare() {
    super.prepare()
    guard let view = collectionView else { return }
    let width = view.bounds.width
    if width != size.width { heights.removeAll(keepingCapacity: true) }
    let gap: CGFloat = 12
    let inset: CGFloat = compact ? 10 : 14
    let columnWidth = max(1, (width - gap * CGFloat(columns - 1)) / CGFloat(columns))
    let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    quadrants.removeAll(keepingCapacity: true)
    rows.removeAll(keepingCapacity: true)
    for section in 0..<view.numberOfSections {
      let column = section % columns
      if section > 0 && column == 0 { top = bottom + gap }
      let x = CGFloat(rtl ? columns - column - 1 : column) * (columnWidth + gap)
      var y = top + inset
      var frames = [CGRect]()
      for item in 0..<view.numberOfItems(inSection: section) {
        let path = IndexPath(item: item, section: section)
        let height = heights[path] ?? (item == 0 ? 68 : compact ? 44 : 58)
        frames.append(CGRect(x: x + inset, y: y, width: max(1, columnWidth - 2 * inset), height: height))
        y += height + 8
      }
      rows.append(frames)
      let rect = CGRect(x: x, y: top, width: columnWidth, height: max(compact ? 130 : 156, y - 8 + inset - top))
      quadrants.append(rect)
      bottom = max(bottom, rect.maxY)
    }
    size = CGSize(width: width, height: bottom)
  }

  override var collectionViewContentSize: CGSize { size }

  override func shouldInvalidateLayout(forBoundsChange bounds: CGRect) -> Bool { bounds.width != size.width }

  override func shouldInvalidateLayout(forPreferredLayoutAttributes preferred: UICollectionViewLayoutAttributes,
                                       withOriginalAttributes original: UICollectionViewLayoutAttributes) -> Bool {
    guard preferred.representedElementCategory == .cell else { return false }
    let height = max(1, ceil(preferred.size.height))
    guard height.isFinite, height != original.size.height, heights[original.indexPath] != height else { return false }
    heights[original.indexPath] = height
    return true
  }

  override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
    guard rows.indices.contains(path.section), rows[path.section].indices.contains(path.item) else { return nil }
    let attributes = UICollectionViewLayoutAttributes(forCellWith: path)
    attributes.frame = rows[path.section][path.item]
    return attributes
  }

  override func layoutAttributesForDecorationView(ofKind kind: String, at path: IndexPath) -> UICollectionViewLayoutAttributes? {
    guard quadrants.indices.contains(path.section) else { return nil }
    let attributes = UICollectionViewLayoutAttributes(forDecorationViewOfKind: kind, with: path)
    attributes.frame = quadrants[path.section]
    attributes.zIndex = -1
    return attributes
  }

  override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
    var result = [UICollectionViewLayoutAttributes]()
    for section in quadrants.indices where quadrants[section].intersects(rect) {
      let path = IndexPath(item: 0, section: section)
      if let background = layoutAttributesForDecorationView(ofKind: Self.paper, at: path) { result.append(background) }
      let frames = rows[section]
      var low = 0, high = frames.count
      while low < high {
        let mid = (low + high) / 2
        if frames[mid].maxY < rect.minY { low = mid + 1 } else { high = mid }
      }
      while low < frames.count && frames[low].minY <= rect.maxY {
        if let item = layoutAttributesForItem(at: IndexPath(item: low, section: section)) { result.append(item) }
        low += 1
      }
    }
    return result
  }

  private final class Quadrant: UICollectionReusableView {
    private var section = 0
    override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
      super.apply(layoutAttributes)
      section = layoutAttributes.indexPath.section
      setNeedsLayout()
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      guard let layout = (superview as? UICollectionView)?.collectionViewLayout as? PhoneMatrixLayout else { return }
      isUserInteractionEnabled = false
      backgroundColor = layout.paperColor
      layer.cornerRadius = 12
      let active = layout.highlighted == section
      layer.borderWidth = active ? 2 : 0.75
      layer.borderColor = (active ? layout.accent : layout.borderColor).resolvedColor(with: traitCollection).cgColor
    }
  }
}
#endif
