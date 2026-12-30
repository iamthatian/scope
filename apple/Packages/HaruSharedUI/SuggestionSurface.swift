#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct SuggestionMenu {
  struct Row: Equatable {
    let name: String
    let symbol: String
    let command: String?
    var beginsGroup = false
  }
  #if os(macOS)
  static let rowHeight: CGFloat = 34
  static let footerHeight: CGFloat = 0
  #else
  static let rowHeight: CGFloat = 46
  static let footerHeight: CGFloat = 0
  #endif
  let items: [Row]
  let selected: Int
  let choose: (Int) -> Void
}

#if os(macOS)
/// The document stays first responder, including while the user scrolls suggestions.
final class SuggestionSurface: NSVisualEffectView, NSTableViewDelegate, NSTableViewDataSource {
  private final class Table: NSTableView {
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  }
  private let table = Table()
  private let scroll = NSScrollView()
  private var model: SuggestionMenu?

  override init(frame: NSRect) {
    super.init(frame: frame)
    material = .contentBackground
    state = .active
    wantsLayer = true
    layer?.cornerRadius = 11
    layer?.masksToBounds = true
    table.headerView = nil
    table.intercellSpacing = .zero
    table.rowHeight = SuggestionMenu.rowHeight
    table.style = .plain
    table.backgroundColor = .clear
    table.addTableColumn(NSTableColumn(identifier: .init("Suggestion")))
    table.delegate = self
    table.dataSource = self
    table.target = self
    table.action = #selector(choose)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.documentView = table
    addSubview(scroll)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    let height = bounds.height >= SuggestionMenu.rowHeight + 32 ? SuggestionMenu.footerHeight : 0
    scroll.frame = NSRect(x: 4, y: height + 4, width: max(0, bounds.width - 8), height: max(0, bounds.height - height - 8))
    table.tableColumns.first?.width = scroll.contentSize.width
  }
  func update(_ value: SuggestionMenu) {
    let reload = model?.items != value.items
    model = value
    layoutSubtreeIfNeeded()
    if reload { table.reloadData() }
    if value.items.indices.contains(value.selected) {
      table.selectRowIndexes(IndexSet(integer: value.selected), byExtendingSelection: false)
      table.scrollRowToVisible(value.selected)
    }
  }
  @objc private func choose() {
    guard let model, model.items.indices.contains(table.clickedRow) else { return }
    model.choose(table.clickedRow)
  }
  func numberOfRows(in tableView: NSTableView) -> Int { model?.items.count ?? 0 }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let item = model?.items[row] else { return nil }
    let id = NSUserInterfaceItemIdentifier("SuggestionRow")
    let cell = tableView.makeView(withIdentifier: id, owner: nil) as? Cell ?? Cell(frame: .zero)
    cell.identifier = id
    cell.icon.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)
    cell.name.stringValue = item.name
    cell.command.stringValue = item.command ?? ""
    cell.toolTip = item.name
    return cell
  }
  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
    let view = SelectionRow()
    view.beginsGroup = model?.items[row].beginsGroup == true
    return view
  }
  private final class SelectionRow: NSTableRowView {
    var beginsGroup = false
    override func drawBackground(in dirtyRect: NSRect) {
      super.drawBackground(in: dirtyRect)
      if beginsGroup {
        NSColor.separatorColor.setFill()
        NSRect(x: 6, y: bounds.minY, width: bounds.width - 12, height: 0.5).fill()
      }
    }
    override func drawSelection(in dirtyRect: NSRect) {
      NSColor.labelColor.withAlphaComponent(0.065).setFill()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).fill()
    }
  }
  private final class Cell: NSTableCellView {
    let icon = NSImageView()
    let name = NSTextField(labelWithString: "")
    let command = NSTextField(labelWithString: "")
    override init(frame: NSRect) {
      super.init(frame: frame)
      command.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
      command.textColor = .secondaryLabelColor
      icon.contentTintColor = .secondaryLabelColor
      name.setContentHuggingPriority(.defaultLow, for: .horizontal)
      name.lineBreakMode = .byTruncatingTail
      name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      let line = NSStackView(views: [icon, name, command])
      line.translatesAutoresizingMaskIntoConstraints = false
      addSubview(line)
      NSLayoutConstraint.activate([
        icon.widthAnchor.constraint(equalToConstant: 20),
        line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
        line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        line.centerYAnchor.constraint(equalTo: centerYAnchor)
      ])
    }
    required init?(coder: NSCoder) { fatalError() }
  }
}
#else
final class SuggestionSurface: UIView, UITableViewDataSource, UITableViewDelegate {
  private let table = UITableView(frame: .zero, style: .plain)
  private var model: SuggestionMenu?
  override init(frame: CGRect) {
    super.init(frame: frame)
    let material = UIVisualEffectView(effect: UIBlurEffect(style: .regular))
    material.frame = bounds
    material.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    addSubview(material)
    layer.cornerRadius = 11
    clipsToBounds = true
    table.backgroundColor = .clear
    table.contentInsetAdjustmentBehavior = .never
    table.separatorStyle = .none
    table.rowHeight = SuggestionMenu.rowHeight
    table.dataSource = self
    table.delegate = self
    table.register(UITableViewCell.self, forCellReuseIdentifier: "suggestion")
    addSubview(table)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layoutSubviews() {
    super.layoutSubviews()
    table.frame = bounds.insetBy(dx: 4, dy: 4)
  }
  func update(_ value: SuggestionMenu) {
    let reload = model?.items != value.items
    model = value
    layoutIfNeeded()
    if reload { table.reloadData() }
    if value.items.indices.contains(value.selected) {
      let index = IndexPath(row: value.selected, section: 0)
      table.selectRow(at: index, animated: false, scrollPosition: .none)
      table.scrollToRow(at: index, at: .none, animated: false)
    }
  }
  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { model?.items.count ?? 0 }
  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "suggestion", for: indexPath)
    guard let item = model?.items[indexPath.row] else { return cell }
    var content = UIListContentConfiguration.valueCell()
    content.image = UIImage(systemName: item.symbol)
    content.text = item.name
    content.textProperties.numberOfLines = 1
    content.secondaryText = item.command
    content.secondaryTextProperties.font = .preferredFont(forTextStyle: .caption1)
    cell.contentConfiguration = content
    cell.backgroundColor = .clear
    return cell
  }
  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    guard let model, model.items.indices.contains(indexPath.row) else { return }
    model.choose(indexPath.row)
  }
}
#endif
