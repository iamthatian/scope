#if os(iOS)
import SwiftUI
import UIKit

#if TASKS
/// Resolve the visible outline in catalog order, sharing the active project
/// index across branches. A flat ForEach gives the list a stable ID per row.
struct PhoneListEntry: Identifiable {
  let list: CollectionRecord
  let depth: Int
  let hasChildren: Bool
  let expanded: Bool
  var id: String { list.id }

  @MainActor static func visible(in w: TaskList) -> [Self] {
    let catalog = w.catalog
    let index = catalog.activeProjects
    let expanded = w.expandedLists
    var result = [Self]()
    var seen = Set<String>()
    func append(_ records: [CollectionRecord], depth: Int) {
      for list in records where seen.insert(list.id).inserted {
        let children = catalog.listChildren(of: list.id, using: index)
        let open = expanded.contains(list.id)
        result.append(Self(list: list, depth: depth, hasChildren: !children.isEmpty, expanded: open))
        if open && !children.isEmpty { append(children, depth: depth + 1) }
      }
    }
    append(catalog.listChildren(of: nil, using: index), depth: 0)
    return result
  }
}
#endif

/// UIKit owns each tap target. SwiftUI's List still supplies section spacing,
/// swipe actions and presentation of the existing nested action menus.
struct PhoneBrowseRow: UIViewRepresentable {
  let title: String
  let icon: String
  let tint: Color
  let selected: Bool
  var expanded = false
  var toggle: (() -> Void)?
  var editIcon: (() -> Void)?
  var editing = false
  let open: () -> Void

  func makeUIView(context: Context) -> Row { Row() }
  func updateUIView(_ row: Row, context: Context) {
    row.configure(self, environment: context.environment)
  }
  func sizeThatFits(_ proposal: ProposedViewSize, uiView: Row, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite else { return nil }
    return CGSize(width: width, height: uiView.height(for: width))
  }
  static func dismantleUIView(_ view: Row, coordinator: ()) { view.invalidateHint() }

  final class Row: UIView {
    private let primary = UIButton(type: .custom)
    private let title = UILabel()
    private let icon = UIImageView()
    private let checkmark = UIImageView()
    private var disclosure: UIButton?
    private var appearance: UIButton?
    private var value: PhoneBrowseRow?
    private var environment = EnvironmentValues()
    private var hint: UUID?
    private var rtl: Bool { environment.layoutDirection == .rightToLeft }
    private var outline: Bool { value?.editIcon != nil }
    private var labelStart: CGFloat { outline ? 58 : 36 }
    private var labelEnd: CGFloat { checkmark.isHidden ? 0 : checkmark.intrinsicContentSize.width + 8 }

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(primary)
      for view in [icon, title, checkmark] as [UIView] {
        view.isUserInteractionEnabled = false
        primary.addSubview(view)
      }
      primary.addTarget(self, action: #selector(activate), for: .touchUpInside)
      primary.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
      icon.contentMode = .center
      checkmark.contentMode = .center
      primary.addTarget(self, action: #selector(press), for: [.touchDown, .touchDragEnter])
      primary.addTarget(self, action: #selector(releasePress), for: [.touchUpInside, .touchUpOutside, .touchDragExit, .touchCancel])
    }
    required init?(coder: NSCoder) { nil }

    func configure(_ row: PhoneBrowseRow, environment: EnvironmentValues) {
      let previous = value
      if previous?.title != row.title || previous?.expanded != row.expanded || !environment.isEnabled {
        invalidateHint()
      }
      value = row
      self.environment = environment
      let color = UIColor(row.tint)
      let body = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
      title.font = row.selected
        ? UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold), compatibleWith: traitCollection)
        : body
      title.numberOfLines = outline ? 1 : 0
      title.textAlignment = rtl ? .right : .left
      title.text = row.title
      primary.isEnabled = environment.isEnabled
      primary.isHidden = row.editing
      primary.accessibilityLabel = row.title
      primary.accessibilityTraits = row.selected ? [.button, .selected] : .button
      icon.isHidden = outline
      let image = UIImage(systemName: row.icon, withConfiguration: UIImage.SymbolConfiguration(font: body))
      icon.image = outline ? nil : image
      icon.tintColor = color
      checkmark.isHidden = outline || !row.selected
      if !checkmark.isHidden {
        checkmark.image = UIImage(systemName: "checkmark",
          withConfiguration: UIImage.SymbolConfiguration(pointSize: body.pointSize, weight: .semibold))
        checkmark.tintColor = color
      }
      if outline {
        if appearance == nil {
          let button = UIButton(type: .custom)
          button.addTarget(self, action: #selector(changeAppearance), for: .touchUpInside)
          addSubview(button)
          appearance = button
        }
        appearance?.setImage(image, for: .normal)
        appearance?.isEnabled = environment.isEnabled
        appearance?.tintColor = color
        appearance?.accessibilityLabel = String(localized: "Edit icon and color for \(row.title)")
      } else {
        appearance?.removeFromSuperview()
        appearance = nil
      }
      if row.toggle != nil {
        if disclosure == nil {
          let button = UIButton(type: .custom)
          button.addTarget(self, action: #selector(toggle), for: .touchUpInside)
          button.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
          button.tintColor = .secondaryLabel
          addSubview(button)
          disclosure = button
        }
        let size = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traitCollection).pointSize
        disclosure?.setImage(UIImage(systemName: "chevron.forward",
          withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold)), for: .normal)
        disclosure?.isEnabled = environment.isEnabled
        disclosure?.accessibilityLabel = row.expanded ? String(localized: "Collapse list") : String(localized: "Expand list")
        let transform = CGAffineTransform(rotationAngle: row.expanded ? (rtl ? -.pi / 2 : .pi / 2) : 0)
        if previous?.title == row.title && previous?.expanded != row.expanded && !environment.accessibilityReduceMotion {
          UIView.animate(withDuration: 0.16) { self.disclosure?.imageView?.transform = transform }
        } else { disclosure?.imageView?.transform = transform }
      } else {
        disclosure?.removeFromSuperview()
        disclosure = nil
      }
      setNeedsLayout()
    }

    func height(for width: CGFloat) -> CGFloat {
      if outline { return max(32, ceil(title.font.lineHeight)) }
      let available = max(1, width - labelStart - labelEnd)
      let size = title.sizeThatFits(CGSize(width: available, height: CGFloat.greatestFiniteMagnitude))
      return ceil(max(size.height, icon.intrinsicContentSize.height, title.font.lineHeight))
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      func rect(_ x: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(x: rtl ? bounds.width - x - width : x, y: (bounds.height - height) / 2, width: width, height: height)
      }
      let start: CGFloat = outline ? labelStart : 0
      primary.frame = rect(start, max(0, bounds.width - start), bounds.height)
      let labelWidth = max(0, bounds.width - labelStart - labelEnd)
      title.frame = CGRect(x: rtl ? labelEnd : labelStart - start, y: 0, width: labelWidth, height: bounds.height)
      if outline {
        disclosure?.frame = rect(0, 18, 24)
        appearance?.frame = rect(24, 28, 32)
      } else {
        icon.frame = rect(0, 24, bounds.height)
        if !checkmark.isHidden { checkmark.frame = rect(bounds.width - labelEnd + 8, labelEnd - 8, bounds.height) }
      }
    }

    @objc private func press() { primary.alpha = 0.5 }
    @objc private func releasePress() { primary.alpha = 1 }
    @objc private func activate() { value?.open() }
    @objc private func toggle() { value?.toggle?() }
    @objc private func changeAppearance() { value?.editIcon?() }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      guard let anchor = gesture.view, let coordinator = environment.haruTooltipCoordinator else { return }
      if gesture.state == .began, environment.isEnabled, let label = anchor.accessibilityLabel {
        invalidateHint()
        let id = UUID()
        hint = id
        coordinator.request(id: id, content: .init(title: label), anchorRect: anchor.convert(anchor.bounds, to: window))
      } else if gesture.state == .ended || gesture.state == .cancelled, let hint {
        coordinator.pointerExited(id: hint)
        self.hint = nil
      }
    }
    func invalidateHint() {
      if let hint { environment.haruTooltipCoordinator?.invalidateTrigger(id: hint) }
      hint = nil
    }
  }
}
#endif
