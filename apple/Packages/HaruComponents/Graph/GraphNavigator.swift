import CoreGraphics
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// Keep traversal order and readiness in Rust. Search only the visible projection.
#if os(macOS)
final class GraphNavigator: NSViewController, NSTableViewDataSource, NSTableViewDelegate,
  NSSearchFieldDelegate
{
  enum Scope: String, CaseIterable {
    case all = "All", order = "Order", ready = "Ready", critical = "Critical"
  }

  let graph: GraphSnapshot
  let navTitle: String
  let accepts: (GraphSnapshot.Node) -> Bool
  let select: (GraphSnapshot.Node) -> Void

  private var query = ""
  private var scope = Scope.all
  private var filtered: [GraphSnapshot.Node] = []
  private var orderLookup: [String: Int] = [:]

  private let segments = NSSegmentedControl()
  private let caption = NSTextField(labelWithString: "Prerequisites appear before the tasks they block.")
  private let searchField = NSSearchField()
  private let tableView = NSTableView()
  private let emptyLabel = NSTextField(labelWithString: "No matches")
  private var availableScopes: [Scope] = Scope.allCases

  init(
    graph: GraphSnapshot,
    title: String = "Find in graph",
    accepts: @escaping (GraphSnapshot.Node) -> Bool = { _ in true },
    select: @escaping (GraphSnapshot.Node) -> Void
  ) {
    self.graph = graph
    self.navTitle = title
    self.accepts = accepts
    self.select = select
    super.init(nibName: nil, bundle: nil)
    self.title = title
    preferredContentSize = CGSize(width: 460, height: 420)
  }

  required init?(coder: NSCoder) { nil }

  override func loadView() {
    let root = NSView(frame: CGRect(x: 0, y: 0, width: 460, height: 420))
    view = root

    let header = NSStackView()
    header.orientation = .horizontal
    header.alignment = .centerY
    header.translatesAutoresizingMaskIntoConstraints = false

    let heading = NSTextField(labelWithString: navTitle)
    heading.font = .systemFont(ofSize: 15, weight: .semibold)
    let close = NSButton(title: "Close", target: self, action: #selector(closeSheet))
    close.bezelStyle = .rounded
    header.addArrangedSubview(heading)
    header.addArrangedSubview(NSView())
    header.addArrangedSubview(close)

    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 10
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(header)

    if !graph.order.isEmpty {
      availableScopes = Scope.allCases.filter { $0 != .critical || !graph.criticalPath.isEmpty }
      segments.segmentCount = availableScopes.count
      for (idx, item) in availableScopes.enumerated() {
        segments.setLabel(item.rawValue, forSegment: idx)
      }
      segments.selectedSegment = 0
      segments.target = self
      segments.action = #selector(scopeChanged)
      stack.addArrangedSubview(segments)
    }

    caption.font = .systemFont(ofSize: 11)
    caption.textColor = HaruColors.textSecondary
    caption.isHidden = true
    stack.addArrangedSubview(caption)

    searchField.placeholderString = "Title, status or ID"
    searchField.delegate = self
    stack.addArrangedSubview(searchField)

    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.drawsBackground = false
    scroll.borderType = .bezelBorder
    scroll.translatesAutoresizingMaskIntoConstraints = false

    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("node"))
    column.resizingMask = .autoresizingMask
    tableView.addTableColumn(column)
    tableView.headerView = nil
    tableView.rowHeight = 36
    tableView.dataSource = self
    tableView.delegate = self
    tableView.target = self
    tableView.action = #selector(rowClicked)
    tableView.doubleAction = #selector(rowClicked)
    scroll.documentView = tableView

    emptyLabel.font = .systemFont(ofSize: 13)
    emptyLabel.textColor = HaruColors.textSecondary
    emptyLabel.alignment = .center
    emptyLabel.translatesAutoresizingMaskIntoConstraints = false

    let listContainer = NSView()
    listContainer.translatesAutoresizingMaskIntoConstraints = false
    listContainer.addSubview(scroll)
    listContainer.addSubview(emptyLabel)
    stack.addArrangedSubview(listContainer)

    root.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
      stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
      stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
      stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
      header.widthAnchor.constraint(equalTo: stack.widthAnchor),
      searchField.widthAnchor.constraint(equalTo: stack.widthAnchor),
      listContainer.widthAnchor.constraint(equalTo: stack.widthAnchor),
      scroll.topAnchor.constraint(equalTo: listContainer.topAnchor),
      scroll.leadingAnchor.constraint(equalTo: listContainer.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: listContainer.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: listContainer.bottomAnchor),
      emptyLabel.centerXAnchor.constraint(equalTo: listContainer.centerXAnchor),
      emptyLabel.centerYAnchor.constraint(equalTo: listContainer.centerYAnchor),
    ])

    orderLookup = Dictionary(
      graph.order.enumerated().map { ($0.element, $0.offset + 1) }, uniquingKeysWith: min)
    reloadMatches()
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    view.window?.makeFirstResponder(searchField)
  }

  private func reloadMatches() {
    let keys: [String]
    switch scope {
    case .all: keys = graph.nodes.map(\.key)
    case .order: keys = graph.order
    case .ready: keys = graph.ready
    case .critical: keys = graph.criticalPath
    }
    let lookup = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.key, $0) })
    filtered = keys.compactMap { lookup[$0] }.filter {
      accepts($0)
        && (query.isEmpty || $0.title.localizedStandardContains(query)
          || $0.state.localizedStandardContains(query) || $0.id.localizedStandardContains(query))
    }
    caption.isHidden = scope != .order
    emptyLabel.isHidden = !filtered.isEmpty
    tableView.reloadData()
    if !filtered.isEmpty {
      tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    }
  }

  @objc private func scopeChanged() {
    let idx = segments.selectedSegment
    guard availableScopes.indices.contains(idx) else { return }
    scope = availableScopes[idx]
    reloadMatches()
  }

  @objc private func rowClicked() {
    let row = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
    guard filtered.indices.contains(row) else { return }
    select(filtered[row])
    closeSheet()
  }

  @objc private func closeSheet() {
    if let window = view.window, let parent = window.sheetParent {
      parent.endSheet(window)
    } else if presentingViewController != nil {
      dismiss(nil)
    } else {
      view.window?.close()
    }
  }

  func controlTextDidChange(_ obj: Notification) {
    query = searchField.stringValue
    reloadMatches()
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    if selector == #selector(NSResponder.cancelOperation(_:)) {
      closeSheet()
      return true
    }
    if selector == #selector(NSResponder.insertNewline(_:)) {
      rowClicked()
      return true
    }
    if selector == #selector(NSResponder.moveDown(_:)), !filtered.isEmpty {
      let next = min(filtered.count - 1, max(0, tableView.selectedRow + 1))
      tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
      tableView.scrollRowToVisible(next)
      return true
    }
    if selector == #selector(NSResponder.moveUp(_:)), !filtered.isEmpty {
      let prev = max(0, tableView.selectedRow - 1)
      tableView.selectRowIndexes(IndexSet(integer: prev), byExtendingSelection: false)
      tableView.scrollRowToVisible(prev)
      return true
    }
    return false
  }

  func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    let node = filtered[row]
    let id = NSUserInterfaceItemIdentifier("GraphNavigatorCell")
    let cell =
      (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView)
      ?? {
        let v = NSTableCellView()
        v.identifier = id
        let titleLabel = NSTextField(labelWithString: "")
        titleLabel.font = .systemFont(ofSize: 13)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        let detailLabel = NSTextField(labelWithString: "")
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = HaruColors.textSecondary
        detailLabel.setContentHuggingPriority(.required, for: .horizontal)
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.tag = 2
        v.addSubview(titleLabel)
        v.addSubview(detailLabel)
        v.textField = titleLabel
        NSLayoutConstraint.activate([
          titleLabel.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 8),
          titleLabel.centerYAnchor.constraint(equalTo: v.centerYAnchor),
          detailLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 8),
          detailLabel.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -8),
          detailLabel.centerYAnchor.constraint(equalTo: v.centerYAnchor),
        ])
        return v
      }()
    let prefix = scope == .order ? orderLookup[node.key].map { "\($0)  " } ?? "" : ""
    let status = node.state == "inProgress" ? "In progress" : node.state.capitalized
    cell.textField?.stringValue = prefix + node.title
    (cell.viewWithTag(2) as? NSTextField)?.stringValue = status
    return cell
  }
}
#else
final class GraphNavigator: UIViewController, UITableViewDataSource, UITableViewDelegate,
  UISearchBarDelegate
{
  enum Scope: String, CaseIterable {
    case all = "All", order = "Order", ready = "Ready", critical = "Critical"
  }

  let graph: GraphSnapshot
  let navTitle: String
  let accepts: (GraphSnapshot.Node) -> Bool
  let select: (GraphSnapshot.Node) -> Void

  private var query = ""
  private var scope = Scope.all
  private var filtered: [GraphSnapshot.Node] = []
  private var orderLookup: [String: Int] = [:]
  private var availableScopes: [Scope] = Scope.allCases

  private let segments = UISegmentedControl()
  private let caption = UILabel()
  private let searchBar = UISearchBar()
  private let tableView = UITableView(frame: .zero, style: .plain)
  private let emptyLabel = UILabel()

  init(
    graph: GraphSnapshot,
    title: String = "Find in graph",
    accepts: @escaping (GraphSnapshot.Node) -> Bool = { _ in true },
    select: @escaping (GraphSnapshot.Node) -> Void
  ) {
    self.graph = graph
    self.navTitle = title
    self.accepts = accepts
    self.select = select
    super.init(nibName: nil, bundle: nil)
    self.title = title
  }

  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = HaruColors.surfaceBase
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: "Close", style: .done, target: self, action: #selector(closeSheet))

    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = 8
    stack.translatesAutoresizingMaskIntoConstraints = false

    if !graph.order.isEmpty {
      availableScopes = Scope.allCases.filter { $0 != .critical || !graph.criticalPath.isEmpty }
      for (idx, item) in availableScopes.enumerated() {
        segments.insertSegment(withTitle: item.rawValue, at: idx, animated: false)
      }
      segments.selectedSegmentIndex = 0
      segments.addTarget(self, action: #selector(scopeChanged), for: .valueChanged)
      let wrapper = UIView()
      segments.translatesAutoresizingMaskIntoConstraints = false
      wrapper.addSubview(segments)
      NSLayoutConstraint.activate([
        segments.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 8),
        segments.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 16),
        segments.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -16),
        segments.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
      ])
      stack.addArrangedSubview(wrapper)
    }

    caption.text = "Prerequisites appear before the tasks they block."
    caption.font = .preferredFont(forTextStyle: .caption1)
    caption.textColor = HaruColors.textSecondary
    caption.textAlignment = .center
    caption.isHidden = true
    stack.addArrangedSubview(caption)

    searchBar.placeholder = "Title, status or ID"
    searchBar.searchBarStyle = .minimal
    searchBar.delegate = self
    stack.addArrangedSubview(searchBar)

    tableView.dataSource = self
    tableView.delegate = self
    stack.addArrangedSubview(tableView)

    emptyLabel.text = "No matches"
    emptyLabel.font = .preferredFont(forTextStyle: .callout)
    emptyLabel.textColor = HaruColors.textSecondary
    emptyLabel.textAlignment = .center
    tableView.backgroundView = emptyLabel

    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])

    orderLookup = Dictionary(
      graph.order.enumerated().map { ($0.element, $0.offset + 1) }, uniquingKeysWith: min)
    reloadMatches()
  }

  private func reloadMatches() {
    let keys: [String]
    switch scope {
    case .all: keys = graph.nodes.map(\.key)
    case .order: keys = graph.order
    case .ready: keys = graph.ready
    case .critical: keys = graph.criticalPath
    }
    let lookup = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.key, $0) })
    filtered = keys.compactMap { lookup[$0] }.filter {
      accepts($0)
        && (query.isEmpty || $0.title.localizedStandardContains(query)
          || $0.state.localizedStandardContains(query) || $0.id.localizedStandardContains(query))
    }
    caption.isHidden = scope != .order
    emptyLabel.isHidden = !filtered.isEmpty
    tableView.reloadData()
  }

  @objc private func scopeChanged() {
    let idx = segments.selectedSegmentIndex
    guard availableScopes.indices.contains(idx) else { return }
    scope = availableScopes[idx]
    reloadMatches()
  }

  @objc private func closeSheet() {
    dismiss(animated: true)
  }

  func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
    query = searchText
    reloadMatches()
  }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    filtered.count
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell =
      tableView.dequeueReusableCell(withIdentifier: "GraphNavigatorCell")
      ?? UITableViewCell(style: .value1, reuseIdentifier: "GraphNavigatorCell")
    let node = filtered[indexPath.row]
    let prefix = scope == .order ? orderLookup[node.key].map { "\($0)  " } ?? "" : ""
    let status = node.state == "inProgress" ? "In progress" : node.state.capitalized
    cell.textLabel?.text = prefix + node.title
    cell.detailTextLabel?.text = status
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    let node = filtered[indexPath.row]
    select(node)
    dismiss(animated: true)
  }
}
#endif

final class GraphMinimap: ChartSurface {
  var graph: GraphSnapshot
  var viewport: CGRect
  var selection: String?
  var scroll: (CGPoint) -> Void

  #if os(macOS)
    private let backdrop = NSVisualEffectView()
  #else
    private let backdrop = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
  #endif
  private var drawing: NativeDrawing!
  private var input: GraphMapInput.Surface!

  init(
    graph: GraphSnapshot,
    viewport: CGRect,
    selection: String?,
    scroll: @escaping (CGPoint) -> Void
  ) {
    self.graph = graph
    self.viewport = viewport
    self.selection = selection
    self.scroll = scroll
    super.init(frame: CGRect(x: 0, y: 0, width: 160, height: 110))
    setup()
  }

  required init?(coder: NSCoder) { nil }

  func update(graph: GraphSnapshot, viewport: CGRect, selection: String?) {
    self.graph = graph
    self.viewport = viewport
    self.selection = selection
    #if os(macOS)
      drawing.needsDisplay = true
    #else
      drawing.setNeedsDisplay()
    #endif
  }

  private func setup() {
    #if os(macOS)
      backdrop.material = .popover
      backdrop.blendingMode = .withinWindow
      backdrop.state = .followsWindowActiveState
      backdrop.wantsLayer = true
      backdrop.layer?.cornerRadius = 10
      backdrop.layer?.masksToBounds = true
      setAccessibilityLabel("Graph overview")
    #else
      backdrop.layer.cornerRadius = 10
      backdrop.clipsToBounds = true
      accessibilityLabel = "Graph overview"
    #endif
    addSubview(backdrop)

    drawing = NativeDrawing { [weak self] context, _, _ in
      self?.paint(in: context)
    }
    input = GraphMapInput.Surface { [weak self] point in
      self?.handleTap(point)
    }

    #if os(macOS)
      backdrop.addSubview(drawing)
      backdrop.addSubview(input)
    #else
      backdrop.contentView.addSubview(drawing)
      backdrop.contentView.addSubview(input)
    #endif
  }

  private func layoutMetrics() -> (scale: CGFloat, inset: CGPoint) {
    let scale = min(146 / max(1, graph.width), 96 / max(1, graph.height))
    let width = graph.width * scale
    let height = graph.height * scale
    let inset = CGPoint(x: (148 - width) / 2, y: (98 - height) / 2)
    return (scale, inset)
  }

  private func paint(in context: CGContext) {
    let (scale, inset) = layoutMetrics()
    let ctx = GraphPaint(context: context)
    context.translateBy(x: inset.x, y: inset.y)
    for node in graph.nodes {
      let box = graph.box(node)
      let rect = CGRect(
        x: box.minX * scale, y: box.minY * scale,
        width: max(1, box.width * scale), height: max(1, box.height * scale))
      ctx.fill(
        CGPath(rect: rect, transform: nil),
        node.key == selection ? HaruColors.accent : HaruColors.textSecondary)
    }
    let visible = viewport.intersection(CGRect(x: 0, y: 0, width: graph.width, height: graph.height))
    if !visible.isNull {
      let rect = CGRect(
        x: visible.minX * scale, y: visible.minY * scale,
        width: max(2, visible.width * scale), height: max(2, visible.height * scale))
      ctx.stroke(CGPath(rect: rect, transform: nil), HaruColors.accent, width: 2)
    }
  }

  private func handleTap(_ point: CGPoint) {
    let (scale, inset) = layoutMetrics()
    scroll(CGPoint(x: (point.x - inset.x) / scale, y: (point.y - inset.y) / scale))
  }

  private func layoutChildren() {
    backdrop.frame = bounds
    let inner = CGRect(x: 6, y: 6, width: max(0, bounds.width - 12), height: max(0, bounds.height - 12))
    drawing.frame = inner
    input.frame = inner
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      layoutChildren()
    }
    override var intrinsicContentSize: NSSize { NSSize(width: 160, height: 110) }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      layoutChildren()
    }
    override var intrinsicContentSize: CGSize { CGSize(width: 160, height: 110) }
  #endif
}
