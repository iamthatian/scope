import SwiftUI

#if os(macOS)
import AppKit
typealias SuggestionTintColor = NSColor
#else
import UIKit
typealias SuggestionTintColor = UIColor
#endif

struct SuggestionMenu {
  struct Row: Equatable {
    let id: String
    let name: String
    let symbol: String?
    let glyph: String?
    let tint: SuggestionTintColor?
    let taskPriorityGlyph: TaskPriorityGlyph?
    let command: String?
    let isShortcut: Bool
    let beginsGroup: Bool

    init(
      id: String? = nil,
      name: String,
      symbol: String? = nil,
      glyph: String? = nil,
      tint: SuggestionTintColor? = nil,
      taskPriorityGlyph: TaskPriorityGlyph? = nil,
      command: String? = nil,
      isShortcut: Bool = true,
      beginsGroup: Bool = false
    ) {
      self.id = id ?? name
      self.name = name
      self.symbol = symbol
      self.glyph = glyph
      self.tint = tint
      self.taskPriorityGlyph = taskPriorityGlyph
      self.command = command
      self.isShortcut = isShortcut
      self.beginsGroup = beginsGroup
    }

    static func == (lhs: Row, rhs: Row) -> Bool {
      lhs.id == rhs.id
        && lhs.name == rhs.name
        && lhs.symbol == rhs.symbol
        && lhs.glyph == rhs.glyph
        && lhs.taskPriorityGlyph == rhs.taskPriorityGlyph
        && lhs.command == rhs.command
        && lhs.isShortcut == rhs.isShortcut
        && lhs.tint == rhs.tint
    }
  }

  #if os(macOS)
  static let rowHeight: CGFloat = 30
  static let maxVisibleRows = 8
  static let minWidth: CGFloat = 180
  static let defaultWidth: CGFloat = 244
  static let maxWidth: CGFloat = 320
  static let footerHeight: CGFloat = 0
  #else
  static let rowHeight: CGFloat = 46
  static let maxVisibleRows = 6
  static let minWidth: CGFloat = 200
  static let defaultWidth: CGFloat = 256
  static let maxWidth: CGFloat = 320
  static let footerHeight: CGFloat = 0
  #endif

  let items: [Row]
  let selected: Int
  let onHover: ((Int) -> Void)?
  let choose: (Int) -> Void

  init(
    items: [Row],
    selected: Int,
    onHover: ((Int) -> Void)? = nil,
    choose: @escaping (Int) -> Void
  ) {
    self.items = items
    self.selected = selected
    self.onHover = onHover
    self.choose = choose
  }

  func preferredWidth(availableWidth: CGFloat) -> CGFloat {
    #if os(macOS)
    let nameFont = NSFont.systemFont(ofSize: 13, weight: .regular)
    let shortcutFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    let detailFont = NSFont.systemFont(ofSize: 11.5, weight: .regular)
    var widest = Self.defaultWidth
    for item in items.prefix(24) {
      let hasIcon = item.symbol != nil || item.glyph != nil || item.taskPriorityGlyph != nil
      let iconWidth: CGFloat = hasIcon ? 24 : 0
      let nameWidth = (item.name as NSString).size(withAttributes: [.font: nameFont]).width
      let trailingWidth: CGFloat
      if let command = item.command, !command.isEmpty {
        let font = item.isShortcut ? shortcutFont : detailFont
        trailingWidth = (command as NSString).size(withAttributes: [.font: font]).width + 12
      } else {
        trailingWidth = 0
      }
      let rowWidth = ceil(iconWidth + nameWidth + trailingWidth + 28)
      if rowWidth > widest { widest = rowWidth }
    }
    let clamped = min(Self.maxWidth, max(Self.minWidth, widest))
    return min(availableWidth, clamped)
    #else
    return min(availableWidth, Self.defaultWidth)
    #endif
  }
}

#if os(macOS)
/// The document or input stays first responder, including while the user scrolls suggestions.
final class SuggestionSurface: NSVisualEffectView, NSTableViewDelegate, NSTableViewDataSource {
  private final class Table: NSTableView {
    var onHoverRow: ((Int) -> Void)?
    private var lastHoveredRow = -1
    private var tracker: NSTrackingArea?

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracker { removeTrackingArea(tracker) }
      let area = NSTrackingArea(
        rect: bounds,
        options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
        owner: self,
        userInfo: nil
      )
      addTrackingArea(area)
      tracker = area
    }

    override func mouseMoved(with event: NSEvent) {
      super.mouseMoved(with: event)
      let point = convert(event.locationInWindow, from: nil)
      let row = self.row(at: point)
      guard row >= 0, row != lastHoveredRow else { return }
      lastHoveredRow = row
      onHoverRow?(row)
    }

    override func mouseExited(with event: NSEvent) {
      super.mouseExited(with: event)
      lastHoveredRow = -1
    }
  }

  private let table = Table()
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
    }
    table.needsDisplay = true
  }

  private let scroll = NSScrollView()
  private var model: SuggestionMenu?

  override init(frame: NSRect) {
    super.init(frame: frame)
    material = .menu
    state = .active
    wantsLayer = true
    layer?.cornerRadius = 9
    layer?.masksToBounds = true
    layer?.borderWidth = 0.5
    layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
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
    table.onHoverRow = { [weak self] row in
      guard let self, let model = self.model, model.items.indices.contains(row) else { return }
      model.onHover?(row)
    }
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.documentView = table
    addSubview(scroll)
    setAccessibilityRole(.list)
    setAccessibilityLabel("Completion candidates")
  }
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    scroll.frame = NSRect(x: 4, y: 4, width: max(0, bounds.width - 8), height: max(0, bounds.height - 8))
    table.tableColumns.first?.width = scroll.contentSize.width
  }

  private var laidOutSize = CGSize.zero
  private var warmCells: [Cell] = []

  func prepareRows() {
    guard warmCells.isEmpty else { return }
    Cell.prewarmSymbols()
    for _ in 0..<SuggestionMenu.maxVisibleRows {
      let cell = Cell(frame: NSRect(x: 0, y: 0, width: SuggestionMenu.defaultWidth, height: SuggestionMenu.rowHeight))
      cell.identifier = NSUserInterfaceItemIdentifier("SuggestionRow")
      warmCells.append(cell)
    }
  }

  func update(_ value: SuggestionMenu) {
    let previousItems = model?.items
    let previousSelection = model?.selected
    let itemsChanged = previousItems != value.items
    let countChanged = previousItems?.count != value.items.count
    let resized = bounds.size != laidOutSize
    if resized { laidOutSize = bounds.size }
    model = value
    if resized { layoutSubtreeIfNeeded() }
    if countChanged { table.noteNumberOfRowsChanged() }
    if itemsChanged || countChanged {
      let count = value.items.count
      for row in 0..<count {
        if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? Cell {
          cell.configure(item: value.items[row], index: row, total: count)
        }
      }
    }
    if value.items.indices.contains(value.selected) {
      if table.selectedRow != value.selected {
        table.selectRowIndexes(IndexSet(integer: value.selected), byExtendingSelection: false)
      }
      if itemsChanged || countChanged || previousSelection != value.selected {
        let rowRect = table.rect(ofRow: value.selected)
        if !table.visibleRect.contains(rowRect) { table.scrollRowToVisible(value.selected) }
      }
    } else if table.selectedRow != -1 {
      table.deselectAll(nil)
    }
  }

  @objc private func choose() {
    guard let model, model.items.indices.contains(table.clickedRow) else { return }
    model.choose(table.clickedRow)
  }

  func numberOfRows(in tableView: NSTableView) -> Int { model?.items.count ?? 0 }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let model, model.items.indices.contains(row) else { return nil }
    let item = model.items[row]
    let id = NSUserInterfaceItemIdentifier("SuggestionRow")
    let cell: Cell
    if let reused = tableView.makeView(withIdentifier: id, owner: nil) as? Cell {
      cell = reused
    } else if let warm = warmCells.popLast() {
      cell = warm
    } else {
      cell = Cell(frame: .zero)
    }
    cell.identifier = id
    cell.configure(item: item, index: row, total: model.items.count)
    return cell
  }

  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
    SelectionRow()
  }

  private final class SelectionRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
      NSColor.labelColor.withAlphaComponent(0.075).setFill()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
    }
  }

  private final class Cell: NSTableCellView {
    let icon = NSImageView()
    let glyphLabel = NSTextField(labelWithString: "")
    let name = NSTextField(labelWithString: "")
    let command = NSTextField(labelWithString: "")
    private var symbolName: String?
    private static var symbolImages: [String: NSImage] = [:]

    static func prewarmSymbols() {
      for symbol in ["tag", "checkmark.circle", "doc.text", "folder", "calendar", "clock", "repeat", "bell", "hand.raised"] {
        if symbolImages[symbol] == nil {
          symbolImages[symbol] = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
      }
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      name.font = .systemFont(ofSize: 13, weight: .regular)
      name.textColor = .labelColor
      name.lineBreakMode = .byTruncatingTail

      command.textColor = .secondaryLabelColor

      icon.contentTintColor = .secondaryLabelColor
      icon.symbolConfiguration = .init(pointSize: 14, weight: .regular)
      icon.imageScaling = .scaleProportionallyDown

      glyphLabel.font = .systemFont(ofSize: 14)
      glyphLabel.alignment = .center

      addSubview(icon)
      addSubview(glyphLabel)
      addSubview(name)
      addSubview(command)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
      super.layout()
      layoutContent()
    }

    override func setFrameSize(_ newSize: NSSize) {
      super.setFrameSize(newSize)
      layoutContent()
    }

    private func layoutContent() {
      let y = bounds.midY - 9
      let iconRect = NSRect(x: 8, y: y, width: 18, height: 18)
      icon.frame = iconRect
      glyphLabel.frame = iconRect
      let commandWidth = command.isHidden ? 0 : ceil(command.intrinsicContentSize.width)
      let commandX = max(iconRect.maxX + 6, bounds.width - 8 - commandWidth)
      command.frame = NSRect(x: commandX, y: y, width: commandWidth, height: 18)
      let nameX = iconRect.maxX + 6
      let nameWidth = max(0, commandX - (command.isHidden ? 0 : 6) - nameX)
      name.frame = NSRect(x: nameX, y: y, width: nameWidth, height: 18)
    }

    func configure(item: SuggestionMenu.Row, index: Int, total: Int) {
      if let priority = item.taskPriorityGlyph {
        icon.image = TaskGlyphImages.priority(priority, size: 14)
        icon.contentTintColor = nil
        icon.isHidden = false
        glyphLabel.isHidden = true
      } else if let glyph = item.glyph, !glyph.isEmpty {
        glyphLabel.stringValue = glyph
        glyphLabel.isHidden = false
        icon.image = nil
        icon.isHidden = true
      } else if let symbol = item.symbol, !symbol.isEmpty {
        if symbolName != symbol {
          symbolName = symbol
          if let cached = Cell.symbolImages[symbol] {
            icon.image = cached
          } else {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            if let image { Cell.symbolImages[symbol] = image }
            icon.image = image
          }
        }
        icon.contentTintColor = item.tint ?? .secondaryLabelColor
        icon.isHidden = false
        glyphLabel.isHidden = true
      } else {
        symbolName = nil
        icon.image = nil
        icon.isHidden = true
        glyphLabel.isHidden = true
      }

      if name.stringValue != item.name { name.stringValue = item.name }
      if let trailing = item.command, !trailing.isEmpty {
        if command.stringValue != trailing { command.stringValue = trailing }
        command.font = item.isShortcut
          ? .monospacedSystemFont(ofSize: 11, weight: .regular)
          : .systemFont(ofSize: 11.5, weight: .regular)
        command.isHidden = false
      } else {
        command.stringValue = ""
        command.isHidden = true
      }

      toolTip = item.name
      var parts = [item.name]
      if let trailing = item.command, !trailing.isEmpty, !item.isShortcut {
        parts.append(trailing)
      }
      parts.append("\(index + 1) of \(total)")
      setAccessibilityLabel(parts.joined(separator: ", "))
      layoutContent()
    }
  }
}

/// Reusable nonactivating floating completion presenter for any AppKit editor or text field.
@MainActor final class SuggestionPresenter: NSObject {
  private final class Panel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
  }

  private var panel: Panel?
  private var surface: SuggestionSurface?
  private var preferredHigh: Bool?
  private weak var parentWindow: NSWindow?
  private var lastParentOrigin: CGPoint?

  var isVisible: Bool { panel?.isVisible == true }

  func prepare() {
    guard panel == nil else { return }
    let overlay = SuggestionSurface(frame: .zero)
    let floating = Panel(
      contentRect: .zero,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    floating.isOpaque = false
    floating.backgroundColor = .clear
    floating.hasShadow = true
    floating.level = .popUpMenu
    floating.isReleasedWhenClosed = false
    floating.hidesOnDeactivate = true
    floating.contentView = overlay
    overlay.prepareRows()
    surface = overlay
    panel = floating
  }

  var onInterruption: (() -> Void)?

  @objc private func interrupted(_ notification: Notification) {
    dismiss()
    onInterruption?()
  }

  func dismiss() {
    NotificationCenter.default.removeObserver(self, name: InteractionContext.interrupted, object: nil)
    preferredHigh = nil
    parentWindow = nil
    lastParentOrigin = nil
    if let panel {
      if let parent = panel.parent {
        parent.removeChildWindow(panel)
      }
      if panel.isVisible { panel.orderOut(nil) }
    }
  }

  func updateInPlace(_ menu: SuggestionMenu) {
    surface?.update(menu)
  }

  @discardableResult
  func present(_ menu: SuggestionMenu, anchorRect: NSRect, in view: NSView, reposition: Bool = false) -> Bool {
    guard !menu.items.isEmpty, let window = view.window, let parent = window.contentView else {
      dismiss()
      return false
    }
    guard window.interaction.permits(.activate, view) else {
      dismiss()
      return false
    }
    if parentWindow !== window {
      NotificationCenter.default.removeObserver(self, name: InteractionContext.interrupted, object: nil)
      NotificationCenter.default.addObserver(self, selector: #selector(interrupted(_:)),
        name: InteractionContext.interrupted, object: window)
    }
    let caret = parent.convert(anchorRect, from: view)
    guard parent.convert(view.visibleRect, from: view).intersects(caret.insetBy(dx: -1, dy: -1)) else {
      dismiss()
      return false
    }
    let area = parent.bounds.insetBy(dx: 8, dy: 8)
    let low = caret.minY - area.minY - 5
    let high = area.maxY - caret.maxY - 5
    let minNeeded = SuggestionMenu.rowHeight + 8
    let desired = CGFloat(min(SuggestionMenu.maxVisibleRows, menu.items.count)) * SuggestionMenu.rowHeight + 8
    guard area.width > 0, max(low, high) >= minNeeded, area.intersects(caret.insetBy(dx: -1, dy: -1)) else {
      dismiss()
      return false
    }

    let useHigh: Bool
    if let existing = preferredHigh {
      let existingSpace = existing ? high : low
      useHigh = existingSpace >= minNeeded ? existing : (high > low)
    } else {
      useHigh = high == low ? parent.isFlipped : high > low
      preferredHigh = useHigh
    }
    let availableVertical = useHigh ? high : low
    let height = min(desired, availableVertical)
    let width = menu.preferredWidth(availableWidth: area.width)
    let x = max(area.minX, min(caret.minX, area.maxX - width))
    let y = useHigh ? caret.maxY + 5 : caret.minY - height - 5

    let frame = CGRect(x: x, y: y, width: width, height: height)
    let windowRect = parent.convert(frame, to: nil)
    let screenRect = window.convertToScreen(windowRect)

    if let panel, let surface {
      let parentChanged = parentWindow !== window
      let parentMoved = lastParentOrigin != window.frame.origin
      var target = panel.frame
      if target.size != screenRect.size {
        target = screenRect
      } else if reposition || parentChanged || parentMoved {
        target.origin = screenRect.origin
      }
      if panel.frame != target { panel.setFrame(target, display: false) }
      parentWindow = window
      lastParentOrigin = window.frame.origin
      surface.update(menu)
      if panel.parent !== window {
        panel.parent?.removeChildWindow(panel)
        window.addChildWindow(panel, ordered: .above)
      }
      if !panel.isVisible { panel.orderFront(nil) }
    } else {
      let overlay = SuggestionSurface(frame: CGRect(origin: .zero, size: frame.size))
      overlay.update(menu)
      let floating = Panel(
        contentRect: screenRect,
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
      )
      floating.isOpaque = false
      floating.backgroundColor = .clear
      floating.hasShadow = true
      floating.level = .popUpMenu
      floating.isReleasedWhenClosed = false
      floating.hidesOnDeactivate = true
      floating.contentView = overlay
      window.addChildWindow(floating, ordered: .above)
      floating.orderFront(nil)
      surface = overlay
      panel = floating
      parentWindow = window
      lastParentOrigin = window.frame.origin
    }
    return true
  }
}

#else
final class SuggestionSurface: UIView, UITableViewDataSource, UITableViewDelegate {
  private func refreshBorder() {
    layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.35).cgColor
  }

  private let table = UITableView(frame: .zero, style: .plain)
  private var model: SuggestionMenu?

  override init(frame: CGRect) {
    super.init(frame: frame)
    let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    material.frame = bounds
    material.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    addSubview(material)
    layer.cornerRadius = 9
    layer.borderWidth = 0.5
    refreshBorder()
    registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
      (surface: SuggestionSurface, _: UITraitCollection) in surface.refreshBorder()
    }
    clipsToBounds = true
    table.backgroundColor = .clear
    table.contentInsetAdjustmentBehavior = .never
    table.separatorStyle = .none
    table.rowHeight = SuggestionMenu.rowHeight
    table.dataSource = self
    table.delegate = self
    table.register(UITableViewCell.self, forCellReuseIdentifier: "suggestion")
    addSubview(table)
    accessibilityLabel = "Completion candidates"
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
    } else if let selected = table.indexPathForSelectedRow {
      table.deselectRow(at: selected, animated: false)
    }
  }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    model?.items.count ?? 0
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "suggestion", for: indexPath)
    guard let model, model.items.indices.contains(indexPath.row) else { return cell }
    let item = model.items[indexPath.row]
    var content = UIListContentConfiguration.valueCell()
    if let priority = item.taskPriorityGlyph {
      content.text = item.name
      content.image = priority.image(size: 14)
      content.imageProperties.tintColor = UIColor(priority.color)
    } else if let glyph = item.glyph, !glyph.isEmpty {
      content.text = "\(glyph)  \(item.name)"
      content.image = nil
    } else {
      content.text = item.name
      if let symbol = item.symbol, !symbol.isEmpty {
        content.image = UIImage(systemName: symbol)
        content.imageProperties.tintColor = item.tint ?? .secondaryLabel
      } else {
        content.image = nil
      }
    }
    content.textProperties.numberOfLines = 1
    content.secondaryText = item.command
    content.secondaryTextProperties.font = item.isShortcut
      ? .monospacedSystemFont(ofSize: 12, weight: .regular)
      : .preferredFont(forTextStyle: .caption1)
    content.secondaryTextProperties.color = .secondaryLabel
    cell.contentConfiguration = content
    cell.backgroundColor = .clear

    let selectionView = UIView()
    selectionView.backgroundColor = UIColor.label.withAlphaComponent(0.08)
    selectionView.layer.cornerRadius = 5
    selectionView.clipsToBounds = true
    cell.selectedBackgroundView = selectionView

    var parts = [item.name]
    if let trailing = item.command, !trailing.isEmpty, !item.isShortcut {
      parts.append(trailing)
    }
    parts.append("\(indexPath.row + 1) of \(model.items.count)")
    cell.accessibilityLabel = parts.joined(separator: ", ")
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    guard let model, model.items.indices.contains(indexPath.row) else { return }
    model.choose(indexPath.row)
  }
}

/// Reusable floating completion presenter for UIKit editors and text fields.
@MainActor final class SuggestionPresenter {
  private var surface: SuggestionSurface?
  private var preferredHigh: Bool?

  var isVisible: Bool { surface?.superview != nil && surface?.isHidden == false }

  func prepare() {}

  func dismiss() {
    preferredHigh = nil
    surface?.removeFromSuperview()
    surface = nil
  }

  func updateInPlace(_ menu: SuggestionMenu) {
    surface?.update(menu)
  }

  @discardableResult
  func present(_ menu: SuggestionMenu, anchorRect: CGRect, in view: UIView, reposition: Bool = false) -> Bool {
    guard !menu.items.isEmpty, let window = view.window else {
      dismiss()
      return false
    }
    guard view.bounds.intersects(anchorRect) else {
      dismiss()
      return false
    }
    var bounds = window.safeAreaLayoutGuide.layoutFrame
    let keyboardTop = window.keyboardLayoutGuide.layoutFrame.minY
    if keyboardTop > bounds.minY {
      bounds.size.height = min(bounds.height, keyboardTop - bounds.minY)
    }
    let area = bounds.insetBy(dx: 8, dy: 8)
    let caret = view.convert(anchorRect, to: window)
    let low = caret.minY - area.minY - 5
    let high = area.maxY - caret.maxY - 5
    let minNeeded = SuggestionMenu.rowHeight + 8
    let desired = CGFloat(min(SuggestionMenu.maxVisibleRows, menu.items.count)) * SuggestionMenu.rowHeight + 8
    guard area.width > 0, max(low, high) >= minNeeded else {
      dismiss()
      return false
    }

    let useHigh: Bool
    if let existing = preferredHigh {
      let existingSpace = existing ? high : low
      useHigh = existingSpace >= minNeeded ? existing : (high > low)
    } else {
      useHigh = high >= low
      preferredHigh = useHigh
    }
    let height = min(desired, useHigh ? high : low)
    let width = menu.preferredWidth(availableWidth: area.width)
    let x = max(area.minX, min(caret.minX, area.maxX - width))
    let y = useHigh ? caret.maxY + 5 : caret.minY - height - 5
    let frame = CGRect(x: x, y: y, width: width, height: height)

    let overlay = surface ?? SuggestionSurface(frame: frame)
    if overlay.superview !== window {
      overlay.layer.shadowColor = UIColor.black.cgColor
      overlay.layer.shadowOpacity = 0.14
      overlay.layer.shadowRadius = 10
      overlay.layer.shadowOffset = CGSize(width: 0, height: 4)
      window.addSubview(overlay)
    }
    overlay.frame = frame
    overlay.isHidden = false
    overlay.update(menu)
    surface = overlay
    return true
  }
}
#endif

/// Bridges SwiftUI inputs to the shared native completion presenter.
@MainActor final class SuggestionHost {
  let presenter = SuggestionPresenter()
  #if os(macOS)
  weak var view: NSView?
  #else
  weak var view: UIView?
  #endif

  func present(_ menu: SuggestionMenu) -> Bool {
    guard let view, view.window != nil else { return false }
    let anchor = CGRect(x: view.bounds.minX, y: view.bounds.maxY,
      width: max(1, view.bounds.width), height: 1)
    return presenter.present(menu, anchorRect: anchor, in: view)
  }

  func update(_ menu: SuggestionMenu) {
    presenter.updateInPlace(menu)
  }

  func dismiss() {
    presenter.dismiss()
  }
}

#if os(macOS)
struct SuggestionAnchorView: NSViewRepresentable {
  let host: SuggestionHost

  final class Anchor: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  func makeNSView(context: Context) -> Anchor {
    let view = Anchor()
    host.view = view
    return view
  }

  func updateNSView(_ view: Anchor, context: Context) {
    host.view = view
  }
}
#else
struct SuggestionAnchorView: UIViewRepresentable {
  let host: SuggestionHost

  final class Anchor: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
  }

  func makeUIView(context: Context) -> Anchor {
    let view = Anchor()
    view.isUserInteractionEnabled = false
    host.view = view
    return view
  }

  func updateUIView(_ view: Anchor, context: Context) {
    host.view = view
  }
}
#endif
