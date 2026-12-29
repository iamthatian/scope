import SwiftUI

#if os(macOS)
import AppKit

// Keep focus and input method composition in the search field. The table only
// virtualizes the results and reveals keyboard selections.
struct PaletteTable: NSViewRepresentable {
  let sections: [PaletteSection]
  let revision: Int
  let selection: PaletteSelectionState
  let activate: (PaletteItem) -> Void
  let hover: (String) -> Void

  private final class Results: NSTableView {
    override var acceptsFirstResponder: Bool { false }
    override func mouseDown(with event: NSEvent) {}
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    let table = Results()
    table.identifier = .init("haru-palette-results")
    table.headerView = nil
    table.style = .plain
    table.backgroundColor = .clear
    table.intercellSpacing = .zero
    table.selectionHighlightStyle = .none
    table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    table.addTableColumn(NSTableColumn(identifier: .init("result")))
    table.autoresizingMask = .width
    table.delegate = context.coordinator
    table.dataSource = context.coordinator
    scroll.documentView = table
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let table = scroll.documentView as? NSTableView else { return }
    context.coordinator.update(table, self, context.environment)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
    // SwiftUI may ask for the ideal size before the first update.
    var height: CGFloat = 14
    for (i, section) in sections.enumerated() {
      if section.id == PaletteMerger.showAllSectionID && sections.count > 1 { height += 11 }
      if !section.title.isEmpty { height += i == 0 ? 23 : 29 }
      for item in section.items {
        height += item.subtitle?.isEmpty == false ? 50 : 38
        if height >= 388 { break }
      }
      if height >= 388 { break }
    }
    return CGSize(width: proposal.width ?? 600, height: min(388, height))
  }

  @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private struct Row {
      var item: PaletteItem?
      var title: String?
      var height: CGFloat
    }
    private var rows = [Row]()
    private var model: PaletteTable?
    private var environment = EnvironmentValues()
    private var indices = [String: Int]()
    fileprivate var height: CGFloat = 0

    func update(_ table: NSTableView, _ next: PaletteTable, _ env: EnvironmentValues) {
      let old = model
      model = next
      environment = env
      let changed = old?.revision != next.revision
      if changed {
        indices.removeAll(keepingCapacity: true)
        rows = [Row(height: 8)]
        for (i, section) in next.sections.enumerated() {
          if section.id == PaletteMerger.showAllSectionID && next.sections.count > 1 {
            rows.append(Row(height: 11))
          }
          if !section.title.isEmpty {
            rows.append(Row(title: section.title, height: i == 0 ? 23 : 29))
          }
          for item in section.items {
            indices[item.id] = rows.count
            rows.append(Row(item: item, height: item.subtitle?.isEmpty == false ? 50 : 38))
          }
        }
        rows.append(Row(height: 6))
        height = rows.reduce(0) { $0 + $1.height }
        table.reloadData()
        table.enclosingScrollView?.invalidateIntrinsicContentSize()
      } else if old?.selection.selectedID != next.selection.selectedID {
        for id in [old?.selection.selectedID, next.selection.selectedID].compactMap({ $0 }) {
          guard let i = indices[id],
            let host = table.view(atColumn: 0, row: i, makeIfNecessary: false) as? PaletteResultCell
          else { continue }
          configure(host, at: i)
        }
      }
      if next.selection.source == .keyboard,
        changed || old?.selection.selectedID != next.selection.selectedID,
        let id = next.selection.selectedID, let i = indices[id] {
        let rect = table.rect(ofRow: i)
        let y = rect.midY - table.visibleRect.height / 2
        table.scroll(NSPoint(x: 0, y: max(0, min(y, height - table.visibleRect.height))))
      }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { rows[row].height }

    private func configure(_ cell: PaletteResultCell, at index: Int) {
      guard let model else { return }
      let row = rows[index]
      cell.configure(item: row.item, heading: row.title,
        highlighted: row.item?.id == model.selection.selectedID,
        environment: environment, hover: model.hover, activate: model.activate)
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      if row == 0 || row == rows.count - 1 { return nil }
      let id = NSUserInterfaceItemIdentifier("palette-result")
      let host = tableView.makeView(withIdentifier: id, owner: self) as? PaletteResultCell
        ?? PaletteResultCell(frame: .zero)
      host.identifier = id
      configure(host, at: row)
      return host
    }
  }
}

#elseif os(iOS)
import UIKit

struct PaletteTable: UIViewRepresentable {
  let sections: [PaletteSection]
  let revision: Int
  let activate: (PaletteItem) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeUIView(context: Context) -> UITableView {
    let table = UITableView(frame: .zero, style: .plain)
    table.dataSource = context.coordinator
    table.delegate = context.coordinator
    table.register(PaletteResultCell.self, forCellReuseIdentifier: "result")
    table.rowHeight = UITableView.automaticDimension
    table.estimatedRowHeight = 64
    table.keyboardDismissMode = .interactive
    return table
  }

  func updateUIView(_ table: UITableView, context: Context) {
    let source = context.coordinator
    let refresh = source.model.revision != revision || source.typeSize != context.environment.dynamicTypeSize
    source.model = self
    source.tips = context.environment.haruTooltipCoordinator
    source.typeSize = context.environment.dynamicTypeSize
    if refresh { table.reloadData() }
  }

  @MainActor final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
    var model: PaletteTable
    var typeSize: DynamicTypeSize?
    weak var tips: TooltipCoordinator?
    init(_ model: PaletteTable) { self.model = model }
    func numberOfSections(in tableView: UITableView) -> Int { model.sections.count }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      model.sections[section].items.count
    }
    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
      let title = model.sections[section].title
      return title.isEmpty ? nil : title
    }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
      let cell = tableView.dequeueReusableCell(withIdentifier: "result", for: indexPath)
      let item = model.sections[indexPath.section].items[indexPath.row]
      (cell as? PaletteResultCell)?.configure(item, tips: tips)
      return cell
    }
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
      tableView.deselectRow(at: indexPath, animated: false)
      model.activate(model.sections[indexPath.section].items[indexPath.row])
    }
  }
}
#endif
