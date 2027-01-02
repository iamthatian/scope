#if os(iOS)
import UIKit

#if TASKS
/// Resolve the visible outline in catalog order, sharing the active project
/// index across branches. A flat list gives the list a stable ID per row.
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

@MainActor struct PhoneBrowseRow {
  let title: String
  let icon: String
  let tint: UIColor
  let selected: Bool
  var expanded = false
  var toggle: (() -> Void)?
  var editIcon: (() -> Void)?
  var editing = false
  let open: () -> Void

  final class Row: UIView {
    private let primary = UIButton(type: .custom)
    private let title = UILabel()
    private let icon = UIImageView()
    private let checkmark = UIImageView()
    private var disclosure: UIButton?
    private var appearance: UIButton?
    private var value: PhoneBrowseRow?
    private weak var tooltip: TooltipCoordinator?
    private var hint: UUID?
    private var rtl: Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }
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

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil { invalidateHint() }
    }

    func configure(_ row: PhoneBrowseRow, tooltip: TooltipCoordinator?) {
      let previous = value
      if previous?.title != row.title || previous?.expanded != row.expanded || !isUserInteractionEnabled {
        invalidateHint()
      }
      value = row
      self.tooltip = tooltip
      let color = row.tint
      let body = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
      title.font = row.selected
        ? UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold), compatibleWith: traitCollection)
        : body
      title.numberOfLines = outline ? 1 : 0
      title.textAlignment = rtl ? .right : .left
      title.text = row.title
      primary.isEnabled = isUserInteractionEnabled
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
        appearance?.isEnabled = isUserInteractionEnabled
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
        disclosure?.isEnabled = isUserInteractionEnabled
        disclosure?.accessibilityLabel = row.expanded ? String(localized: "Collapse list") : String(localized: "Expand list")
        let transform = CGAffineTransform(rotationAngle: row.expanded ? (rtl ? -.pi / 2 : .pi / 2) : 0)
        if previous?.title == row.title && previous?.expanded != row.expanded && !UIAccessibility.isReduceMotionEnabled {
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
      guard let anchor = gesture.view, let coordinator = tooltip else { return }
      if gesture.state == .began, isUserInteractionEnabled, let label = anchor.accessibilityLabel {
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
      if let hint { tooltip?.invalidateTrigger(id: hint) }
      hint = nil
    }
  }
}
#endif

final class PhoneDirectory: UITableViewController {
  struct Entry {
    let value: PhoneBrowseRow
    var depth = 0
    var menu: UIMenu?
    var swipes: [UIContextualAction] = []
    var draft: String?
    var placeholder = ""
    var commit: ((String?) -> Void)?
    var record: Row?
    init(_ value: PhoneBrowseRow) { self.value = value }
  }

  struct Section {
    let title: String
    var entries: [Entry] = []
    var add: UIAction?
  }

  private var sections = [Section]()
  private weak var tooltip: TooltipCoordinator?
  private weak var library: AppModel?

  func apply(_ sections: [Section], library: AppModel, tooltip: TooltipCoordinator?) {
    loadViewIfNeeded()
    self.library = library
    self.tooltip = tooltip
    self.sections = sections
    if !tableView.visibleCells.contains(where: { ($0 as? Cell)?.field.isFirstResponder == true }) {
      tableView.reloadData()
    }
    navigationController?.navigationBar.prefersLargeTitles = true
  }

  override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    sections[section].entries.count
  }
  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    sections[section].title.isEmpty ? nil : sections[section].title
  }
  override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    let group = sections[section]
    guard let action = group.add else { return nil }
    let title = UILabel()
    title.text = group.title.uppercased()
    title.font = .preferredFont(forTextStyle: .footnote)
    title.textColor = .secondaryLabel
    title.accessibilityTraits = .header
    let add = UIButton(type: .system, primaryAction: action)
    add.setTitle(nil, for: .normal)
    add.accessibilityLabel = action.title
    add.widthAnchor.constraint(equalToConstant: 44).isActive = true
    let row = UIStackView(arrangedSubviews: [title, add])
    row.directionalLayoutMargins = .init(top: 4, leading: 16, bottom: 4, trailing: 0)
    row.isLayoutMarginsRelativeArrangement = true
    return row
  }
  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let entry = sections[indexPath.section].entries[indexPath.row]
    let cell = tableView.dequeueReusableCell(withIdentifier: "entry") as? Cell ?? Cell(style: .default, reuseIdentifier: "entry")
    cell.update(entry, tooltip: tooltip, library: library)
    return cell
  }
  override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                          point: CGPoint) -> UIContextMenuConfiguration? {
    guard let menu = sections[indexPath.section].entries[indexPath.row].menu else { return nil }
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
  }
  override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
    let items = sections[indexPath.section].entries[indexPath.row].swipes
    guard !items.isEmpty else { return nil }
    let actions = UISwipeActionsConfiguration(actions: items)
    actions.performsFirstActionWithFullSwipe = false
    return actions
  }

  private final class Cell: UITableViewCell, UITextFieldDelegate {
    private let row = PhoneBrowseRow.Row()
    let field = UITextField()
    private var commit: ((String?) -> Void)?
    private var depth: CGFloat = 0
    private var preview: PhoneRecordCell?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      contentView.addSubview(row)
      contentView.addSubview(field)
      field.delegate = self
      field.returnKeyType = .done
      let cancel = UIButton(type: .system)
      cancel.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
      cancel.tintColor = .secondaryLabel
      cancel.accessibilityLabel = String(localized: "Cancel")
      cancel.addAction(UIAction { [weak self] _ in self?.finish(cancel: true) }, for: .touchUpInside)
      cancel.frame.size = CGSize(width: 38, height: 40)
      field.rightView = cancel
      field.rightViewMode = .always
    }
    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
      super.prepareForReuse()
      row.invalidateHint()
      if field.isFirstResponder { field.resignFirstResponder() }
      field.isHidden = true
      commit = nil
      preview?.removeFromSuperview()
      preview = nil
      row.isHidden = false
    }

    func update(_ entry: Entry, tooltip: TooltipCoordinator?, library: AppModel?) {
      depth = CGFloat(entry.depth) * 14
      row.configure(entry.value, tooltip: tooltip)
      commit = entry.commit
      field.isHidden = entry.draft == nil
      field.text = entry.draft
      field.placeholder = entry.placeholder
      separatorInset.left = 52
      if !field.isHidden, !field.isFirstResponder {
        DispatchQueue.main.async { [weak self] in
          guard let self, !self.field.isHidden, self.field.window != nil,
            !self.field.isFirstResponder, self.commit != nil
          else { return }
          self.field.becomeFirstResponder()
        }
      }
      if let record = entry.record, let library {
        let preview = preview ?? PhoneRecordCell(frame: .zero)
        if preview.superview == nil { contentView.addSubview(preview) }
        self.preview = preview
        preview.bind(library, row: record, card: false, enabled: true, tooltip: tooltip, open: { _ in entry.value.open() })
        row.isHidden = true
      } else {
        preview?.removeFromSuperview()
        preview = nil
        row.isHidden = false
      }
      setNeedsLayout()
    }
    override func systemLayoutSizeFitting(_ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
                                         verticalFittingPriority vertical: UILayoutPriority) -> CGSize {
      if let preview {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
        attributes.size = CGSize(width: targetSize.width, height: 64)
        return preview.preferredLayoutAttributesFitting(attributes).size
      }
      return CGSize(width: targetSize.width, height: max(44, row.height(for: targetSize.width - 32 - depth) + 12))
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      preview?.frame = contentView.bounds
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      let frame = contentView.bounds.insetBy(dx: 16, dy: 0)
      row.frame = CGRect(x: frame.minX + (rtl ? 0 : depth), y: 0, width: max(0, frame.width - depth), height: frame.height)
      field.frame = CGRect(x: row.frame.minX + (rtl ? 0 : 58), y: 0, width: max(0, row.bounds.width - 58), height: frame.height)
    }
    override var keyCommands: [UIKeyCommand]? {
      [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancel))]
    }
    @objc private func cancel() { finish(cancel: true) }
    private func finish(cancel: Bool) {
      guard let commit, field.markedTextRange == nil else { return }
      self.commit = nil
      field.resignFirstResponder()
      commit(cancel ? nil : field.text)
    }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool { finish(cancel: false); return false }
    func textFieldDidEndEditing(_ textField: UITextField) { finish(cancel: false) }
  }
}

final class PhoneTabPicker: UITableViewController, UISearchResultsUpdating {
  private let options: [(String, String)]
  private var filtered: [(String, String)]
  private let selected: String
  private let choose: (String) -> Void
  init(_ options: [(String, String)], selected: String, choose: @escaping (String) -> Void) {
    self.options = options
    self.filtered = options
    self.selected = selected
    self.choose = choose
    super.init(style: .insetGrouped)
  }
  required init?(coder: NSCoder) { nil }
  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "Extra tab")
    navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    if options.count > 10 {
      let search = UISearchController()
      search.searchResultsUpdater = self
      search.obscuresBackgroundDuringPresentation = false
      navigationItem.searchController = search
    }
  }
  func updateSearchResults(for searchController: UISearchController) {
    let text = searchController.searchBar.text ?? ""
    filtered = text.isEmpty ? options : options.filter { $0.1.localizedCaseInsensitiveContains(text) }
    tableView.reloadData()
  }
  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { filtered.count }
  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "tab") ?? UITableViewCell(style: .default, reuseIdentifier: "tab")
    var content = cell.defaultContentConfiguration()
    content.text = filtered[indexPath.row].1
    cell.contentConfiguration = content
    cell.accessoryType = filtered[indexPath.row].0 == selected ? .checkmark : .none
    return cell
  }
  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    choose(filtered[indexPath.row].0)
    navigationController?.presentingViewController?.dismiss(animated: true)
  }
}
