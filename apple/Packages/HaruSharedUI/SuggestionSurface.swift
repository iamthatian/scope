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
    let command: String?
    let isShortcut: Bool
    let beginsGroup: Bool

    init(
      id: String? = nil,
      name: String,
      symbol: String? = nil,
      glyph: String? = nil,
      tint: SuggestionTintColor? = nil,
      command: String? = nil,
      isShortcut: Bool = true,
      beginsGroup: Bool = false
    ) {
      self.id = id ?? name
      self.name = name
      self.symbol = symbol
      self.glyph = glyph
      self.tint = tint
      self.command = command
      self.isShortcut = isShortcut
      self.beginsGroup = beginsGroup
    }

    static func == (lhs: Row, rhs: Row) -> Bool {
      lhs.id == rhs.id
        && lhs.name == rhs.name
        && lhs.symbol == rhs.symbol
        && lhs.glyph == rhs.glyph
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
      let hasIcon = item.symbol != nil || item.glyph != nil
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

  func update(_ value: SuggestionMenu) {
    let reload = model?.items != value.items
    model = value
    layoutSubtreeIfNeeded()
    if reload { table.reloadData() }
    if value.items.indices.contains(value.selected) {
      if table.selectedRow != value.selected {
        table.selectRowIndexes(IndexSet(integer: value.selected), byExtendingSelection: false)
      }
      table.scrollRowToVisible(value.selected)
    } else {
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
    let cell = tableView.makeView(withIdentifier: id, owner: nil) as? Cell ?? Cell(frame: .zero)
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

    override init(frame: NSRect) {
      super.init(frame: frame)
      name.font = .systemFont(ofSize: 13, weight: .regular)
      name.textColor = .labelColor
      name.setContentHuggingPriority(.defaultLow, for: .horizontal)
      name.lineBreakMode = .byTruncatingTail
      name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

      command.textColor = .secondaryLabelColor
      command.setContentHuggingPriority(.required, for: .horizontal)
      command.setContentCompressionResistancePriority(.required, for: .horizontal)

      icon.contentTintColor = .secondaryLabelColor
      icon.symbolConfiguration = .init(pointSize: 14, weight: .regular)

      glyphLabel.font = .systemFont(ofSize: 14)
      glyphLabel.alignment = .center

      let line = NSStackView(views: [icon, glyphLabel, name, command])
      line.spacing = 6
      line.alignment = .centerY
      line.translatesAutoresizingMaskIntoConstraints = false
      addSubview(line)
      NSLayoutConstraint.activate([
        icon.widthAnchor.constraint(equalToConstant: 18),
        glyphLabel.widthAnchor.constraint(equalToConstant: 18),
        line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
        line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        line.centerYAnchor.constraint(equalTo: centerYAnchor),
      ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(item: SuggestionMenu.Row, index: Int, total: Int) {
      if let glyph = item.glyph, !glyph.isEmpty {
        glyphLabel.stringValue = glyph
        glyphLabel.isHidden = false
        icon.image = nil
        icon.isHidden = true
      } else if let symbol = item.symbol, !symbol.isEmpty {
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = item.tint ?? .secondaryLabelColor
        icon.isHidden = false
        glyphLabel.isHidden = true
      } else {
        icon.image = nil
        icon.isHidden = true
        glyphLabel.isHidden = true
      }

      name.stringValue = item.name
      if let trailing = item.command, !trailing.isEmpty {
        command.stringValue = trailing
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
    }
  }
}

/// Reusable nonactivating floating completion presenter for any AppKit editor or text field.
@MainActor final class SuggestionPresenter {
  private final class Panel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
  }

  private var panel: Panel?
  private var surface: SuggestionSurface?
  private var preferredHigh: Bool?

  var isVisible: Bool { panel?.isVisible == true }

  func dismiss() {
    preferredHigh = nil
    if let panel {
      panel.parent?.removeChildWindow(panel)
      panel.orderOut(nil)
    }
    panel = nil
    surface = nil
  }

  func updateInPlace(_ menu: SuggestionMenu) {
    surface?.update(menu)
  }

  @discardableResult
  func present(_ menu: SuggestionMenu, anchorRect: NSRect, in view: NSView) -> Bool {
    guard !menu.items.isEmpty, let window = view.window, let parent = window.contentView else {
      dismiss()
      return false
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
      if panel.frame != screenRect { panel.setFrame(screenRect, display: false) }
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
    }
    return true
  }
}

#else
final class SuggestionSurface: UIView, UITableViewDataSource, UITableViewDelegate {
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
    layer.borderColor = UIColor.separator.withAlphaComponent(0.35).cgColor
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
    if let glyph = item.glyph, !glyph.isEmpty {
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

  func dismiss() {
    preferredHigh = nil
    surface?.removeFromSuperview()
    surface = nil
  }

  func updateInPlace(_ menu: SuggestionMenu) {
    surface?.update(menu)
  }

  @discardableResult
  func present(_ menu: SuggestionMenu, anchorRect: CGRect, in view: UIView) -> Bool {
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
