import AppKit
@testable import HaruBench

/// Scroll-only control for the uniform, single-priority UXWorkload. Never used
/// by the shipping app.
/// "native" and "allocate" render the same static AppKit controls, varying reuse.
@MainActor
final class TaskTableBench: NSScrollView {
  enum Mode: String { case native, allocate }
  private let source: Source
  required init?(coder: NSCoder) { fatalError() }
  init(_ w: TaskList, mode: Mode, frame: NSRect) {
    source = Source(w, mode)
    super.init(frame: frame)
    let scroll = self
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    let table = NSTableView()
    table.headerView = nil
    table.style = .plain
    table.backgroundColor = .clear
    table.intercellSpacing = .zero
    table.rowHeight = 34
    table.usesAutomaticRowHeights = false
    table.selectionHighlightStyle = .none
    let column = NSTableColumn(identifier: .init("task"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    table.autoresizingMask = [.width]
    scroll.documentView = table
    table.delegate = source
    table.dataSource = source
    table.reloadData()
  }



  @MainActor final class Source: NSObject, NSTableViewDelegate, NSTableViewDataSource {
    let model: TaskList
    let section: TaskSection
    let properties: Set<TaskPropertyKey>
    let mode: Mode
    var constructed = 0
    var reused = 0
    init(_ model: TaskList, _ mode: Mode) {
      let sections = model.sections.filter { !$0.rows.isEmpty }
      precondition(sections.count == 1 && sections[0].rows.count == UXWorkload.count)
      self.model = model
      self.section = sections[0]
      self.properties = model.listProperties
      self.mode = mode
    }

    func numberOfRows(in tableView: NSTableView) -> Int { section.rows.count + 1 }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { row == 0 ? 32 : 34 }

    func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row index: Int) -> NSView? {
      if index == 0 {
        return NSTextField(labelWithString: (section.label ?? "Tasks") + " · " + String(section.rows.count))
      }
      let item = section.rows[index - 1]
      let key = NSUserInterfaceItemIdentifier(mode.rawValue)
      let recycled = mode == .allocate ? nil : table.makeView(withIdentifier: key, owner: self)
      if recycled == nil { constructed += 1 } else { reused += 1 }
      let cell = recycled as? NativeCell ?? NativeCell(frame: .zero)
      if mode != .allocate { cell.identifier = key }
      cell.bind(item, model)
      return cell
    }
  }

  static func verify(_ scroll: NSScrollView) {
    guard let table = scroll.documentView as? NSTableView, let source = table.delegate as? Source else {
      preconditionFailure("Expected benchmark table")
    }
    print("cells created=\(source.constructed) reused=\(source.reused) width=\(table.tableColumns[0].width)")
    precondition(source.constructed > 0 && table.tableColumns[0].width > 800)
    precondition(source.mode == .allocate ? source.reused == 0 : source.reused > 0)
  }

  /// Static fixture renderer. The native buttons intentionally have no actions.
  final class NativeCell: NSTableCellView {
    let title = NSTextField(labelWithString: "")
    let done = NSButton()
    let status = NSButton()
    let priority = NSButton()
    let add = NSButton()
    override init(frame: NSRect) {
      super.init(frame: frame)
      title.font = .systemFont(ofSize: 14)
      title.lineBreakMode = .byTruncatingTail
      addSubview(title)
      for button in [done, status, priority, add] {
        button.title = ""
        button.isBordered = false
        button.imagePosition = .imageLeading
        button.font = .systemFont(ofSize: 12)
        button.contentTintColor = .secondaryLabelColor
        if button !== done {
          button.wantsLayer = true
          button.layer?.cornerRadius = 12
          button.layer?.borderWidth = 1
          button.layer?.borderColor = NSColor.separatorColor.cgColor
        }
        addSubview(button)
      }
      priority.image = NSImage(systemSymbolName: "flag", accessibilityDescription: "Priority")
      add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Add property")
    }
    required init?(coder: NSCoder) { fatalError() }
    func bind(_ item: Todo, _ model: TaskList) {
      title.stringValue = item.name
      done.image = NSImage(systemSymbolName: item.breadcrumbSymbol, accessibilityDescription: "Complete")
      let stage = model.stage(item)
      status.title = stage.name
      status.image = NSImage(systemSymbolName: stage.symbol, accessibilityDescription: nil)
      status.contentTintColor = boardColor(stage.tint)
      needsLayout = true
    }
    override func layout() {
      super.layout()
      done.frame = NSRect(x: 50, y: 7, width: 20, height: 20)
      title.frame = NSRect(x: 78, y: 7, width: max(0, bounds.width - 300), height: 20)
      status.frame = NSRect(x: bounds.width - 180, y: 5, width: 100, height: 24)
      priority.frame = NSRect(x: bounds.width - 76, y: 5, width: 24, height: 24)
      add.frame = NSRect(x: bounds.width - 48, y: 5, width: 24, height: 24)
    }
  }
}
