import Foundation
#if os(macOS)
import AppKit

/// Keep focus and input method composition in the search field. The table only
/// virtualizes the results and reveals keyboard selections.
@MainActor
final class PaletteTable: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
  private final class Results: NSTableView {
    override var acceptsFirstResponder: Bool { false }
    override func mouseDown(with event: NSEvent) {}
  }

  private struct Row {
    var item: PaletteItem?
    var title: String?
    var height: CGFloat
  }

  var activate: (PaletteItem) -> Void = { _ in }
  var hover: (String) -> Void = { _ in }

  private let table = Results()
  private var rows = [Row]()
  private var sections = [PaletteSection]()
  private var revision: Int?
  private var selection = PaletteSelectionState()
  private var compact = false
  private var indices = [String: Int]()
  private(set) var contentHeight: CGFloat = 0

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    hasVerticalScroller = true
    autohidesScrollers = true
    drawsBackground = false
    automaticallyAdjustsContentInsets = false
    contentInsets = NSEdgeInsetsZero
    clipsToBounds = true
    contentView.clipsToBounds = true

    table.identifier = .init("haru-palette-results")
    table.headerView = nil
    table.style = .plain
    table.backgroundColor = .clear
    table.intercellSpacing = .zero
    table.selectionHighlightStyle = .none
    table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    table.addTableColumn(NSTableColumn(identifier: .init("result")))
    table.autoresizingMask = .width
    table.delegate = self
    table.dataSource = self
    documentView = table
  }

  required init?(coder: NSCoder) { nil }

  func update(
    sections nextSections: [PaletteSection],
    revision nextRevision: Int,
    selection nextSelection: PaletteSelectionState,
    compact nextCompact: Bool = false
  ) {
    let oldSelection = selection
    let changed = revision != nextRevision || compact != nextCompact
    sections = nextSections
    revision = nextRevision
    selection = nextSelection
    compact = nextCompact

    if changed {
      indices.removeAll(keepingCapacity: true)
      rows = compact ? [] : [Row(height: 8)]
      for (i, section) in sections.enumerated() {
        if section.id == PaletteMerger.showAllSectionID && sections.count > 1 {
          rows.append(Row(height: 11))
        }
        if !section.title.isEmpty {
          rows.append(Row(title: section.title, height: i == 0 ? 23 : 29))
        }
        for item in section.items {
          indices[item.id] = rows.count
          rows.append(Row(
            item: item,
            height: compact ? HaruMetrics.Menu.rowHeight : (item.subtitle?.isEmpty == false ? 50 : 38)
          ))
        }
      }
      if !compact { rows.append(Row(height: 6)) }
      contentHeight = rows.reduce(0) { $0 + $1.height }
      table.reloadData()
      invalidateIntrinsicContentSize()
    } else if oldSelection.selectedID != selection.selectedID {
      for id in [oldSelection.selectedID, selection.selectedID].compactMap({ $0 }) {
        guard let i = indices[id],
          let host = table.view(atColumn: 0, row: i, makeIfNecessary: false) as? PaletteResultCell
        else { continue }
        configure(host, at: i)
      }
    }

    if selection.source == .keyboard,
      changed || oldSelection.selectedID != selection.selectedID,
      let id = selection.selectedID, let i = indices[id]
    {
      let rect = table.rect(ofRow: i)
      let y = rect.midY - table.visibleRect.height / 2
      table.scroll(NSPoint(x: 0, y: max(0, min(y, contentHeight - table.visibleRect.height))))
    }
  }

  func preferredHeight(max maxHeight: CGFloat = 388) -> CGFloat {
    var height: CGFloat = compact ? 0 : 14
    for (i, section) in sections.enumerated() {
      if section.id == PaletteMerger.showAllSectionID && sections.count > 1 { height += 11 }
      if !section.title.isEmpty { height += i == 0 ? 23 : 29 }
      for item in section.items {
        height += compact ? HaruMetrics.Menu.rowHeight : (item.subtitle?.isEmpty == false ? 50 : 38)
        if height >= maxHeight { return maxHeight }
      }
    }
    return min(maxHeight, height)
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { rows[row].height }

  private func configure(_ cell: PaletteResultCell, at index: Int) {
    let row = rows[index]
    cell.configure(
      item: row.item,
      heading: row.title,
      highlighted: row.item?.id == selection.selectedID,
      compact: compact,
      hover: { [weak self] id in self?.hover(id) },
      activate: { [weak self] item in self?.activate(item) }
    )
  }

  func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
    if !compact && (row == 0 || row == rows.count - 1) { return nil }
    let id = NSUserInterfaceItemIdentifier("palette-result")
    let host = tableView.makeView(withIdentifier: id, owner: self) as? PaletteResultCell
      ?? PaletteResultCell(frame: .zero)
    host.identifier = id
    configure(host, at: row)
    return host
  }
}

#elseif os(iOS)
import UIKit

@MainActor
final class PaletteTable: UITableView, UITableViewDataSource, UITableViewDelegate {
  var activate: (PaletteItem) -> Void = { _ in }
  weak var tips: TooltipCoordinator?

  private var sections = [PaletteSection]()
  private var revision: Int?
  private var highlighted: String?

  override init(frame: CGRect, style: UITableView.Style = .plain) {
    super.init(frame: frame, style: style)
    dataSource = self
    delegate = self
    register(PaletteResultCell.self, forCellReuseIdentifier: "result")
    rowHeight = UITableView.automaticDimension
    estimatedRowHeight = 64
    keyboardDismissMode = .interactive
    backgroundColor = .clear
  }

  required init?(coder: NSCoder) { nil }

  func update(
    sections nextSections: [PaletteSection],
    revision nextRevision: Int,
    highlighted nextHighlighted: String? = nil
  ) {
    let refresh = revision != nextRevision
    let reveal = highlighted != nextHighlighted
    sections = nextSections
    revision = nextRevision
    highlighted = nextHighlighted
    if refresh { reloadData() }
    if refresh || reveal, let highlighted {
      for (section, group) in sections.enumerated() {
        if let row = group.items.firstIndex(where: { $0.id == highlighted }) {
          let indexPath = IndexPath(row: row, section: section)
          selectRow(at: indexPath, animated: false, scrollPosition: .none)
          scrollToRow(at: indexPath, at: .none, animated: false)
          break
        }
      }
    }
  }

  func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    sections[section].items.count
  }

  func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    let title = sections[section].title
    return title.isEmpty ? nil : title
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "result", for: indexPath)
    let item = sections[indexPath.section].items[indexPath.row]
    (cell as? PaletteResultCell)?.configure(item, tips: tips)
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: false)
    activate(sections[indexPath.section].items[indexPath.row])
  }
}
#endif
