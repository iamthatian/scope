import AppKit
import Combine
import QuartzCore

/// Two-pass native table layout engine:
/// Pass 1: Content-aware column sizing with manual width preservation, redistribution, and overflow.
/// Pass 2: Row heights from max wrapped cell height in each row + vertical padding.
@MainActor
final class HaruTableLayout {
  static let horizontalPadding: CGFloat = 11
  static let verticalPadding: CGFloat = 8
  static let minRowHeight: CGFloat = 32
  static let minColumnWidth: CGFloat = 72
  static let emptyColumnPreferredWidth: CGFloat = 116
  static let cornerRadius: CGFloat = 6

  // Reserved perimeter chrome dimensions (outside the table grid — zero overlap, zero layout shift)
  static let topRailHeight: CGFloat = 22
  static let rightRailGap: CGFloat = 4
  static let rightRailWidth: CGFloat = 20
  static let bottomRailGap: CGFloat = 4
  static let bottomRailHeight: CGFloat = 20

  static func rightReserve(editable: Bool) -> CGFloat {
    editable ? (rightRailGap + rightRailWidth) : 0
  }

  static func bottomReserve(editable: Bool) -> CGFloat {
    editable ? (bottomRailGap + bottomRailHeight) : 0
  }

  private(set) var columnWidths: [CGFloat] = []
  private(set) var columnX: [CGFloat] = []
  private(set) var rowHeights: [CGFloat] = []
  private(set) var rowY: [CGFloat] = []
  private(set) var totalWidth: CGFloat = 0
  private(set) var totalHeight: CGFloat = 0

  /// User-dragged column widths keyed by column index.
  private(set) var manualWidths: [Int: CGFloat] = [:]

  private var sampledWidths: (minimum: [CGFloat], preferred: [CGFloat], populated: [Bool])?
  private var measuredWidths: [CGFloat] = []
  private var fittingWidths: [CGFloat] = []
  private var cachedTable: HaruTableBlock?
  private var cachedAvailableWidth: CGFloat = 0
  private var cachedFontSize: CGFloat = 0
  private var cachedManualWidths: [Int: CGFloat] = [:]
  private var cellAttrCache: [CellCacheKey: NSAttributedString] = [:]
  private var cellWidthCache: [CellCacheKey: CGFloat] = [:]
  private var cellHeightCache: [CellHeightKey: (height: CGFloat, fittingWidth: CGFloat)] = [:]

  private struct CellCacheKey: Hashable {
    let cell: HaruTableCell
    let isHeader: Bool
    let alignment: HaruTableAlignment
    let fontSizeHalf: Int
  }

  private struct CellHeightKey: Hashable {
    let cell: HaruTableCell
    let isHeader: Bool
    let alignment: HaruTableAlignment
    let fontSizeHalf: Int
    let widthHalf: Int
  }

  private func intrinsicWidth(
    for cell: HaruTableCell,
    isHeader: Bool,
    alignment: HaruTableAlignment,
    baseFont: NSFont
  ) -> CGFloat {
    let key = CellCacheKey(
      cell: cell, isHeader: isHeader,
      alignment: alignment, fontSizeHalf: Int((baseFont.pointSize * 2).rounded()))
    if let hit = cellWidthCache[key] {
      HaruEditorTrace.count("table.width.cacheHits")
      return hit
    }
    HaruEditorTrace.count("table.width.cacheMisses")
    let width = attributedString(
      for: cell, isHeader: isHeader, alignment: alignment, baseFont: baseFont
    ).size().width
    if cellWidthCache.count > 4096 { cellWidthCache.removeAll(keepingCapacity: true) }
    cellWidthCache[key] = width
    return width
  }

  func restoreWidths(_ widths: [Int: CGFloat]?) {
    manualWidths = widths ?? [:]
  }

  func setManualWidth(_ width: CGFloat, forColumn col: Int) {
    manualWidths[col] = max(Self.minColumnWidth, round(width))
  }

  func resetManualWidth(forColumn col: Int) {
    manualWidths.removeValue(forKey: col)
  }

  func adjustManualWidthsForColumnInsert(at index: Int) {
    guard !manualWidths.isEmpty else { return }
    var next: [Int: CGFloat] = [:]
    for (col, w) in manualWidths {
      next[col >= index ? col + 1 : col] = w
    }
    manualWidths = next
  }

  func adjustManualWidthsForColumnDelete(at index: Int) {
    guard !manualWidths.isEmpty else { return }
    var next: [Int: CGFloat] = [:]
    for (col, w) in manualWidths where col != index {
      next[col > index ? col - 1 : col] = w
    }
    manualWidths = next
  }

  func adjustManualWidthsForColumnMove(from src: Int, to dst: Int) {
    guard !manualWidths.isEmpty, src != dst else { return }
    var next: [Int: CGFloat] = [:]
    for (col, w) in manualWidths {
      if col == src {
        next[dst] = w
      } else if src < dst, col > src, col <= dst {
        next[col - 1] = w
      } else if dst < src, col >= dst, col < src {
        next[col + 1] = w
      } else {
        next[col] = w
      }
    }
    manualWidths = next
  }

  func attributedString(
    for cell: HaruTableCell,
    isHeader: Bool,
    alignment: HaruTableAlignment,
    baseFont: NSFont
  ) -> NSAttributedString {
    let key = CellCacheKey(
      cell: cell,
      isHeader: isHeader,
      alignment: alignment,
      fontSizeHalf: Int((baseFont.pointSize * 2).rounded())
    )
    if let hit = cellAttrCache[key] { return hit }
    let built = HaruTableBlock.renderCellAttributed(
      cell, isHeader: isHeader, alignment: alignment, baseFont: baseFont)
    if cellAttrCache.count > 4096 { cellAttrCache.removeAll(keepingCapacity: true) }
    cellAttrCache[key] = built
    return built
  }

  func compute(
    table: HaruTableBlock,
    availableWidth: CGFloat,
    baseFont: NSFont
  ) {
    let trace = HaruEditorTrace.begin("HaruTableLayout.compute")
    defer { trace.end() }
    let width = max(180, floor(availableWidth))
    let cols = table.columnCount
    // Prune any out-of-range manual widths if column count shrank externally.
    if manualWidths.keys.contains(where: { $0 >= cols }) {
      manualWidths = manualWidths.filter { $0.key < cols }
    }
    let sameContent = cachedTable == table && abs(cachedFontSize - baseFont.pointSize) < 0.1
    if sameContent, abs(cachedAvailableWidth - width) < 0.5,
      cachedManualWidths == manualWidths
    {
      HaruEditorTrace.count("table.compute.cacheHits")
      return
    }
    HaruEditorTrace.count("table.compute.cacheMisses")
    cachedTable = table
    cachedAvailableWidth = width
    cachedFontSize = baseFont.pointSize
    cachedManualWidths = manualWidths

    let rows = table.totalRowCount
    let hPad = Self.horizontalPadding * 2
    let vPad = Self.verticalPadding * 2

    // Pass 1: Measure intrinsic min & preferred widths across header + sampled rows.
    var minWidths = Array(repeating: Self.minColumnWidth, count: cols)
    var prefWidths = Array(repeating: Self.minColumnWidth, count: cols)
    var hasContent = Array(repeating: false, count: cols)
    if sameContent, let sampledWidths {
      (minWidths, prefWidths, hasContent) = sampledWidths
    } else {
      let sampleCount = min(rows, 120)
      for r in 0..<sampleCount {
        let isHeader = r == 0
        let row = table.row(at: r)
        for c in 0..<cols {
          if !row.cells[c].text.isEmpty { hasContent[c] = true }
          let attr = attributedString(
            for: row.cells[c], isHeader: isHeader, alignment: table.alignments[c], baseFont: baseFont)
          let natural = ceil(intrinsicWidth(
            for: row.cells[c], isHeader: isHeader, alignment: table.alignments[c], baseFont: baseFont)) + hPad + 2
          prefWidths[c] = max(prefWidths[c], natural)
          let text = attr.string
          if rows > sampleCount && !text.isEmpty && text.utf16.count <= 12 {
            // Keep compact values together in large tables. When the
            // columns no longer fit, the existing grid scrolls horizontally.
            minWidths[c] = max(minWidths[c], min(natural, 136))
          } else if !text.isEmpty {
            let firstToken = text.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? text
            let tokenW = ceil(
              (String(firstToken.prefix(12)) as NSString).size(
                withAttributes: [.font: HaruDocumentTypography.tableFont(header: isHeader, base: baseFont)]
              ).width
            ) + hPad
            minWidths[c] = max(minWidths[c], min(tokenW, 136))
          }
        }
      }
      sampledWidths = (minWidths, prefWidths, hasContent)
    }
    for c in 0..<cols {
      prefWidths[c] = max(Self.minColumnWidth, min(prefWidths[c], width * 0.65))
    }
    for c in 0..<cols where !hasContent[c] {
      prefWidths[c] = max(minWidths[c], min(Self.emptyColumnPreferredWidth, width * 0.45))
    }

    let sumMin = minWidths.reduce(0, +)
    var allocated = Array(repeating: Self.minColumnWidth, count: cols)

    // Resolved widths are frozen once any column is manually resized. A
    // manual resize adjusts only the targeted column; contentWidth may exceed
    // viewportWidth, which is a legitimate scrollable layout result.
    let hasManual = !manualWidths.isEmpty
    if hasManual {
      let seed: [CGFloat]
      if columnWidths.count == cols {
        seed = columnWidths
      } else {
        // New table shape: derive a sensible baseline, then apply manual widths.
        seed = prefWidths.map { max($0.rounded(.down), Self.minColumnWidth) }
      }
      for c in 0..<cols {
        if let manual = manualWidths[c] {
          allocated[c] = max(Self.minColumnWidth, manual.rounded())
        } else {
          allocated[c] = max(Self.minColumnWidth, seed[c])
        }
      }
    } else if sumMin >= width {
      // Wide table whose minimum widths exceed the document column:
      // honor minimums and let horizontal scroll handle overflow.
      for c in 0..<cols { allocated[c] = minWidths[c] }
    } else {
      let sumPref = prefWidths.reduce(0, +)
      if sumPref <= width {
        // Distribute extra space gently by preference weight so narrow columns stay compact.
        let extra = width - sumPref
        for c in 0..<cols {
          let weight = sumPref > 0 ? (prefWidths[c] / sumPref) : (1.0 / CGFloat(cols))
          allocated[c] = floor(prefWidths[c] + extra * weight)
        }
      } else {
        // Compress proportionally between minWidths and prefWidths.
        let flexTotal = max(1, sumPref - sumMin)
        let availableFlex = width - sumMin
        for c in 0..<cols {
          let flex = max(0, prefWidths[c] - minWidths[c])
          allocated[c] = floor(minWidths[c] + availableFlex * (flex / flexTotal))
        }
      }
      let remainder = width - allocated.reduce(0, +)
      if cols > 0 { allocated[cols - 1] += remainder }
    }

    columnWidths = allocated
    columnX = []
    columnX.reserveCapacity(cols)
    var cx: CGFloat = 0
    for w in allocated {
      columnX.append(cx)
      cx += w
    }
    totalWidth = cx

    // Each measured line still fits when a column narrows no further than
    // its widest rendered line. Widening beyond the measured width can
    // combine lines, so measure again in that case.
    if sameContent, measuredWidths.count == cols, fittingWidths.count == cols,
      allocated.indices.allSatisfy({ allocated[$0] >= fittingWidths[$0] && allocated[$0] <= measuredWidths[$0] }) {
      HaruEditorTrace.count("table.height.reusedRows", UInt64(rows))
      return
    }
    measuredWidths = allocated
    fittingWidths = Array(repeating: Self.minColumnWidth, count: cols)
    // Pass 2: Measure wrapped height per cell to compute uniform row height per row.
    rowHeights = Array(repeating: Self.minRowHeight, count: rows)
    rowY = Array(repeating: 0, count: rows)
    var cy: CGFloat = 0
    let measureOptions: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
    for r in 0..<rows {
      let isHeader = r == 0
      let row = table.row(at: r)
      var maxCellH: CGFloat = 0
      for c in 0..<cols {
        let contentW = max(24, allocated[c] - hPad)
        let cellText = row.cells[c].text
        if cellText.isEmpty { continue }
        let attr = attributedString(
          for: row.cells[c], isHeader: isHeader, alignment: table.alignments[c], baseFont: baseFont)
        let singleW = intrinsicWidth(
          for: row.cells[c], isHeader: isHeader, alignment: table.alignments[c], baseFont: baseFont)
        let single = singleW <= contentW && !cellText.contains("\n")
        let heightKey = CellHeightKey(
          cell: row.cells[c], isHeader: isHeader, alignment: table.alignments[c],
          fontSizeHalf: Int((baseFont.pointSize * 2).rounded()),
          widthHalf: single ? 0 : Int((contentW * 2).rounded()))
        let cellH: CGFloat
        HaruEditorTrace.count("table.height.measuredCells")
        if let cached = cellHeightCache[heightKey] {
          HaruEditorTrace.count("table.height.cacheHits")
          fittingWidths[c] = max(fittingWidths[c], cached.fittingWidth)
          cellH = cached.height
        } else {
          HaruEditorTrace.count("table.height.cacheMisses")
          let rect = single ? NSRect(origin: .zero, size: attr.size()) : attr.boundingRect(
            with: NSSize(width: contentW, height: .greatestFiniteMagnitude),
            options: measureOptions,
            context: nil
          )
          let fitting = min(allocated[c], ceil(rect.width) + hPad)
          fittingWidths[c] = max(fittingWidths[c], fitting)
          cellH = ceil(rect.height)
          if cellHeightCache.count > 16384 { cellHeightCache.removeAll(keepingCapacity: true) }
          cellHeightCache[heightKey] = (cellH, fitting)
        }
        if cellH > maxCellH { maxCellH = cellH }
      }
      let rh = max(Self.minRowHeight, maxCellH + vPad)
      rowY[r] = cy
      rowHeights[r] = rh
      cy += rh
    }
    totalHeight = cy
  }

  func cellRect(row: Int, col: Int) -> NSRect {
    guard row >= 0, row < rowY.count, col >= 0, col < columnX.count else { return .zero }
    return NSRect(x: columnX[col], y: rowY[row], width: columnWidths[col], height: rowHeights[row])
  }

  func selectionRect(for range: HaruTableCellRange) -> NSRect {
    let minR = max(0, min(rowY.count - 1, range.minRow))
    let maxR = max(0, min(rowY.count - 1, range.maxRow))
    let minC = max(0, min(columnX.count - 1, range.minCol))
    let maxC = max(0, min(columnX.count - 1, range.maxCol))
    guard minR <= maxR, minC <= maxC, !rowY.isEmpty, !columnX.isEmpty else { return .zero }
    let x = columnX[minC]
    let y = rowY[minR]
    let maxX = columnX[maxC] + columnWidths[maxC]
    let maxY = rowY[maxR] + rowHeights[maxR]
    return NSRect(x: x, y: y, width: maxX - x, height: maxY - y)
  }

  /// O(log N) binary search for visible row range intersecting `minY...maxY`.
  func visibleRowRange(minY: CGFloat, maxY: CGFloat) -> Range<Int> {
    let count = rowY.count
    guard count > 0 else { return 0..<0 }
    var lo = 0, hi = count
    while lo < hi {
      let mid = (lo + hi) / 2
      if rowY[mid] + rowHeights[mid] < minY { lo = mid + 1 } else { hi = mid }
    }
    let start = lo
    lo = start; hi = count
    while lo < hi {
      let mid = (lo + hi) / 2
      if rowY[mid] <= maxY { lo = mid + 1 } else { hi = mid }
    }
    return start..<lo
  }

  /// Returns column divider index `1...columnCount` (right boundary of column `index - 1`)
  /// if `point` is within `tolerance` of a vertical column boundary.
  func hitTestColumnDivider(at point: NSPoint, tolerance: CGFloat = 4.5) -> Int? {
    guard point.y >= 0, point.y <= totalHeight, !columnX.isEmpty else { return nil }
    for c in 1..<columnX.count {
      if abs(point.x - columnX[c]) <= tolerance {
        return c
      }
    }
    if abs(point.x - totalWidth) <= tolerance {
      return columnX.count
    }
    return nil
  }

  func hitTestCell(at point: NSPoint) -> HaruTableCellPos? {
    guard point.x >= 0, point.x <= totalWidth, point.y >= 0, point.y <= totalHeight else { return nil }
    let vis = visibleRowRange(minY: point.y, maxY: point.y)
    guard let r = vis.first(where: { point.y >= rowY[$0] && point.y <= rowY[$0] + rowHeights[$0] }) else {
      return nil
    }
    for c in 0..<columnX.count {
      if point.x >= columnX[c] && point.x <= columnX[c] + columnWidths[c] {
        return HaruTableCellPos(row: r, col: c)
      }
    }
    return nil
  }
}

/// First-class TextKit 2 attachment representing a structured `HaruTableBlock` in `NSTextStorage`.
@MainActor
final class HaruTableAttachment: NSTextAttachment {
  #if HARU_BENCH
  lazy var editorBoard = NSPasteboard.withUniqueName()
  #else
  var editorBoard: NSPasteboard { .general }
  #endif
  let tableID: UUID
  var table: HaruTableBlock { didSet { layout.restoreWidths(table.widths) } }
  var baseFont: NSFont
  var isEditable: Bool = true
  let layout = HaruTableLayout()

  var onCommit: ((HaruTableBlock) -> Void)?
  var onDeleteTable: (() -> Void)?
  var onHandoff: ((TableFocusHandoff) -> Void)?
  var onReflow: (() -> Void)?

  weak var hostView: HaruTableView?

  init(table: HaruTableBlock, baseFont: NSFont, tableID: UUID = UUID()) {
    self.tableID = tableID
    self.table = table
    self.baseFont = baseFont
    super.init(data: nil, ofType: nil)
    layout.restoreWidths(table.widths)
    self.allowsTextAttachmentView = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewProvider(
    for parentView: NSView?,
    location: any NSTextLocation,
    textContainer: NSTextContainer?
  ) -> NSTextAttachmentViewProvider? {
    NativeAttachmentViewProvider.make(for: .table, attachment: self, parent: parentView,
      container: textContainer, location: location, fallback: table.toTSV()) {
      HaruTableAttachmentViewProvider(textAttachment: self, parentView: parentView,
        textLayoutManager: textContainer?.textLayoutManager, location: location)
    }
  }
}

extension HaruTableAttachment: NativeAttachmentMeasurer {
  func measureAttachment(_ proposal: AttachmentProposal) -> AttachmentMeasurement {
    let width = max(240, floor(proposal.lineWidth))
    let right = HaruTableLayout.rightReserve(editable: isEditable)
    let bottom = HaruTableLayout.bottomReserve(editable: isEditable)
    let top = isEditable ? HaruTableLayout.topRailHeight : 0
    let viewport = max(180, width - right)
    layout.compute(table: table, availableWidth: viewport, baseFont: baseFont)
    let grid = CGRect(x: 0, y: top, width: min(viewport, layout.totalWidth), height: ceil(layout.totalHeight))
    let reserved = CGRect(x: 0, y: 0, width: width, height: grid.maxY + bottom)
    let controls = CGRect(x: 0, y: 0, width: grid.width + right, height: reserved.height)
    return AttachmentMeasurement(reserved: reserved, content: grid, interaction: grid, controls: controls)
  }
}

@MainActor
final class HaruTableAttachmentViewProvider: NativeAttachmentViewProvider {
  override func loadView() {
    HaruEditorTrace.count("attachment.loadView")
    guard let attachment = textAttachment as? HaruTableAttachment else {
      super.loadView()
      return
    }
    let tableView = HaruTableView(attachment: attachment)
    attachment.hostView = tableView
    if let editor {
      tableView.presentation.host = tableView
      tableView.presentation.bind(to: editor.attachmentMembership, editor: editor,
        attachment: attachment, offset: occurrence)
    }
    mount(tableView)
  }
}

/// Subtle perimeter rail button that highlights softly on hover without obscuring table content.
@MainActor
final class HaruTableRailButton: NSButton {
  enum Kind { case menu, addRow, addCol }
  var kind: Kind = .menu
  var onPressChanged: ((Bool) -> Void)?
  private var hovering = false
  private var area: NSTrackingArea?
  private let tipID = UUID()
  var haruTip: HaruTooltipContent?

  override func mouseDown(with event: NSEvent) {
    onPressChanged?(true)
    super.mouseDown(with: event)
    onPressChanged?(false)
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    isBordered = false
    wantsLayer = true
    layer?.cornerRadius = 5
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    guard area == nil else { return }
    let next = NSTrackingArea(
      rect: .zero,
      options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(next)
    area = next
  }

  override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    hovering = true
    updateChrome()
    if let haruTip { _ = haruRequestTooltip(id: tipID, content: haruTip, in: bounds) }
  }

  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    hovering = false
    updateChrome()
    haruExitTooltip(id: tipID)
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if window != nil, newWindow == nil {
      hovering = false
      haruInvalidateTooltip(id: tipID)
    }
    super.viewWillMove(toWindow: newWindow)
  }

  func updateChrome() {
    let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let bg: NSColor
    if hovering {
      bg = isDark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.065)
    } else {
      bg = isDark ? NSColor.white.withAlphaComponent(0.035) : NSColor.black.withAlphaComponent(0.025)
    }
    let border = isDark ? NSColor.white.withAlphaComponent(hovering ? 0.16 : 0.08)
                        : NSColor.black.withAlphaComponent(hovering ? 0.12 : 0.06)
    layer?.backgroundColor = bg.cgColor
    layer?.borderColor = border.cgColor
    layer?.borderWidth = 0.5
    contentTintColor = hovering ? .labelColor : .secondaryLabelColor
  }
}

@MainActor
private enum TableClipboard {
  static func cells(from item: NSPasteboardItem, editingText: Bool) -> [[HaruTableCell]]? {
    if let fragment = Formatting.readNativeFragment(item), fragment.text == "\u{fffc}",
      let table = fragment.richBlocks.blocks.first?.objects.first?.table
    {
      return ([table.header] + table.rows).map(\.cells)
    }
    if let markdown = item.string(forType: Formatting.source) ?? item.string(forType: Formatting.standardMarkdown),
      let table = HaruTableBlock.fromMarkdown(markdown)
    {
      return ([table.header] + table.rows).map(\.cells)
    }
    if let html = item.data(forType: .html), let markdown = Formatting.markdown(html: html),
      let table = HaruTableBlock.fromMarkdown(markdown)
    {
      return ([table.header] + table.rows).map(\.cells)
    }
    // Decode TSV directly. Converting through Markdown can drop empty rows
    // and interpret a literal cell value as inline formatting.
    let tsv = item.string(forType: Formatting.tsvType)
    let plain = item.string(forType: .string)
    if let text = tsv ?? plain, tsv != nil || text.contains("\t"),
      let grid = HaruTableBlock.fromTSV(text, allowScalar: !editingText)
    {
      return grid.map { $0.map { HaruTableCell(text: $0) } }
    }
    // Plain multiline prose remains text while editing a cell. A grid
    // selection accepts a vertical column or a single literal value.
    guard !editingText else { return nil }
    if let markdown = Formatting.read(item), let table = HaruTableBlock.fromMarkdown(markdown) {
      return ([table.header] + table.rows).map(\.cells)
    }
    guard let plain else { return nil }
    return HaruTableBlock.fromTSV(plain, allowScalar: true)?.map { $0.map { HaruTableCell(text: $0) } }
  }
}

/// The app menu can dispatch before AppKit offers the focused view a key equivalent.
@MainActor protocol TableHistoryResponder: AnyObject {
  func performTableHistory(redo: Bool)
}

/// Single reusable cell text editor — never allocated per cell.
private final class HaruTableCellEditor: NSTextView, TableHistoryResponder {
  var placeholderText: String?
  var onTab: ((Bool) -> Void)?            // shift
  var onReturn: ((Bool, Bool) -> Void)?   // (shift, command)
  weak var tableAttachment: HaruTableAttachment?
  var onArrowCross: ((Int, Int) -> Bool)? // (dRow, dCol)
  var onEscape: (() -> Void)?
  var onSelectAllTable: (() -> Void)?
  var onHistory: ((Bool) -> Void)?
  var onRectangularPaste: (([[HaruTableCell]]) -> Bool)?

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    if string.isEmpty, let placeholder = placeholderText, !placeholder.isEmpty {
      let attrs: [NSAttributedString.Key: Any] = [
        .font: font ?? NSFont.systemFont(ofSize: 13.5, weight: .semibold),
        .foregroundColor: NSColor.tertiaryLabelColor.withAlphaComponent(0.75),
        .paragraphStyle: defaultParagraphStyle ?? NSParagraphStyle.default,
      ]
      (placeholder as NSString).draw(in: bounds, withAttributes: attrs)
    }
  }

  override func doCommand(by selector: Selector) {
    // Always let IME composition (e.g. Korean Hangul) take precedence over table navigation.
    if hasMarkedText() {
      super.doCommand(by: selector)
      return
    }
    switch selector {
    case #selector(NSResponder.insertTab(_:)):
      onTab?(false)
      return
    case #selector(NSResponder.insertBacktab(_:)):
      onTab?(true)
      return
    case #selector(NSResponder.insertNewline(_:)):
      let flags = NSApp.currentEvent?.modifierFlags ?? []
      onReturn?(flags.contains(.shift), flags.contains(.command))
      return
    case #selector(NSResponder.cancelOperation(_:)):
      onEscape?()
      return
    case #selector(NSResponder.moveLeft(_:)):
      if selectedRange() == NSRange(location: 0, length: 0), onArrowCross?(0, -1) == true { return }
    case #selector(NSResponder.moveRight(_:)):
      if selectedRange() == NSRange(location: string.utf16.count, length: 0),
        onArrowCross?(0, 1) == true { return }
    case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
      let up = selector == #selector(NSResponder.moveUp(_:))
      if atVisualEdge(up: up), onArrowCross?(up ? -1 : 1, 0) == true { return }
    default:
      break
    }
    super.doCommand(by: selector)
  }

  private func atVisualEdge(up: Bool) -> Bool {
    let range = selectedRange()
    guard selectedRanges.count == 1, range.length == 0, let storage = textStorage,
      range.location <= storage.length else { return false }
    let edge = up ? 0 : storage.length
    if range.location == edge { return true }
    guard let layout = textLayoutManager, let content = layout.textContentManager else { return false }
    layout.ensureLayout(for: content.documentRange)
    layout.enumerateTextLayoutFragments(
      from: content.documentRange.endLocation, options: [.ensuresLayout, .ensuresExtraLineFragment]
    ) { _ in false }
    guard let row = EditorGeometry.visualLine(in: self, at: range.location, affinity: selectionAffinity),
      let boundary = EditorGeometry.visualLine(in: self, at: edge) else { return false }
    return row.range == boundary.range
  }

  override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
    tableAttachment?.isEditable == true &&
      super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
  }

  override func selectAll(_ sender: Any?) {
    let full = NSRange(location: 0, length: (string as NSString).length)
    if selectedRange() == full {
      onSelectAllTable?()
    } else {
      super.selectAll(sender)
    }
  }

  override func paste(_ sender: Any?) {
    guard let tableAttachment, tableAttachment.isEditable else { return }
    let board = tableAttachment.editorBoard
    if let item = board.pasteboardItems?.first {
      if let grid = TableClipboard.cells(from: item, editingText: true),
        onRectangularPaste?(grid) == true { return }
      // Semantic URL paste inside a table cell (over selection or standalone URL at caret).
      if let rawURL = (item.string(forType: .URL) ?? item.string(forType: .string))?
        .trimmingCharacters(in: .whitespacesAndNewlines),
        let parsedURL = URL(string: rawURL),
        let scheme = parsedURL.scheme?.lowercased(),
        ["http", "https", "mailto", "haru"].contains(scheme),
        !rawURL.contains(where: \.isWhitespace)
      {
        let range = selectedRange()
        let label: String
        if range.length > 0, let storage = textStorage {
          label = (storage.string as NSString).substring(with: range)
        } else {
          label = rawURL
        }
        var attrs = typingAttributes
        attrs[RichRun.key("url")] = rawURL
        attrs[.link] = parsedURL
        attrs[.foregroundColor] = NSColor.linkColor
        attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        let linked = NSAttributedString(string: label, attributes: attrs)
        if shouldChangeText(in: range, replacementString: label) {
          textStorage?.replaceCharacters(in: range, with: linked)
          didChangeText()
          setSelectedRange(NSRange(location: range.location + linked.length, length: 0))
          return
        }
      }
    }
    super.pasteAsPlainText(sender)
  }

  private func toggleInlineRun(_ kind: String) {
    guard let storage = textStorage, let attachment = tableAttachment, attachment.isEditable else { return }
    let range = selectedRange()
    guard range.location <= storage.length, NSMaxRange(range) <= storage.length else { return }
    let key = RichRun.key(kind)
    func toggled(_ attrs: [NSAttributedString.Key: Any], remove: Bool) -> [NSAttributedString.Key: Any] {
      var result = attrs
      result[key] = remove ? nil : "1"
      return HaruTableBlock.cellAttributes(result, isHeader: placeholderText != nil, baseFont: attachment.baseFont)
    }
    if range.length == 0 {
      typingAttributes = toggled(typingAttributes, remove: typingAttributes[key] != nil)
      return
    }
    guard shouldChangeText(in: range, replacementString: nil) else { return }
    var runs: [(NSRange, [NSAttributedString.Key: Any])] = []
    storage.enumerateAttributes(in: range) { attrs, part, _ in runs.append((part, attrs)) }
    let remove = runs.allSatisfy { $0.1[key] != nil }
    storage.beginEditing()
    for (part, attrs) in runs { storage.setAttributes(toggled(attrs, remove: remove), range: part) }
    storage.endEditing()
    didChangeText()
  }

  func performTableHistory(redo: Bool) {
    guard window?.firstResponder === self, !hasMarkedText() else { return }
    onHistory?(redo)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    // AppKit walks the entire view tree when looking for a key equivalent.
    guard window?.firstResponder === self else { return false }
    if event.type == .keyDown, !hasMarkedText() {
      let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
      if (event.keyCode == 36 || event.keyCode == 76), mods == .command {
        if !event.isARepeat { onReturn?(false, true) }
        return true
      }
      if mods.contains(.command) {
        let key = event.charactersIgnoringModifiers?.lowercased()
        if key == "z", mods == .command || mods == [.command, .shift] {
          performTableHistory(redo: mods.contains(.shift))
          return true
        }
        if mods == .command {
          switch key {
          case "b": toggleInlineRun("bold"); return true
          case "i": toggleInlineRun("italic"); return true
          case "u": toggleInlineRun("underline"); return true
          case "e": toggleInlineRun("code"); return true
          default: break
          }
        }
      }
    }
    return super.performKeyEquivalent(with: event)
  }
}

/// Dedicated native AppKit table view embedded inside TextKit 2 via `HaruTableAttachment`.
/// Uses lightweight custom drawing for all cells + a single reusable `NSTextView` for the active cell,
/// with quiet perimeter controls positioned strictly outside cell content.
@MainActor
final class HaruTableView: NSView, NSTextViewDelegate, TableHistoryResponder {
  let attachment: HaruTableAttachment
  let presentation = AttachmentPresentation()
  private let outline = CALayer()
  private(set) var measurement: AttachmentMeasurement?
  private var selectionObservation: AnyCancellable?
  private var columnGesture: (table: HaruTableBlock, revision: UInt64?)?

  private var scrollView: HaruEmbeddedScrollView?
  private let gridView: HaruTableGridCanvas
  private lazy var cellEditor: HaruTableCellEditor = makeCellEditor()

  private var activeCell: HaruTableCellPos?
  private var cellSelection: HaruTableCellRange?
  private var isEditingCell = false
  private var isResizingColumn = false
  private var trackingAreaRef: NSTrackingArea?

  private enum HoverRegion: Equatable {
    case cells
    case topBar
    case rightEdge
    case bottomEdge
  }
  private struct InteractionState {
    var hoveredRegion: HoverRegion?
    var pressedControl: HaruTableRailButton.Kind?
    var menuPresented = false
    var resizingColumn: Int?
  }
  private var interaction = InteractionState() {
    didSet {
      if interaction.hoveredRegion != oldValue.hoveredRegion
        || interaction.pressedControl != oldValue.pressedControl
        || interaction.menuPresented != oldValue.menuPresented
        || interaction.resizingColumn != oldValue.resizingColumn
      {
        updateControlVisibility()
      }
    }
  }
  private lazy var leftFade = CAGradientLayer()
  private lazy var rightFade = CAGradientLayer()
  private var scrollObserver: NSObjectProtocol?

  // Quiet perimeter controls (reserved outside the table grid — shown only on hover or focus)
  private lazy var tableCaption = NSTextField(labelWithString: "Table")
  private lazy var menuButton = HaruTableRailButton()
  private lazy var addRowButton = HaruTableRailButton()
  private lazy var addColButton = HaruTableRailButton()

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  init(attachment: HaruTableAttachment) {
    self.attachment = attachment
    self.gridView = HaruTableGridCanvas(attachment: attachment)
    super.init(frame: .zero)
    identifier = NSUserInterfaceItemIdentifier("HaruAttachmentHost")
    wantsLayer = true

    addSubview(gridView)
    outline.cornerRadius = HaruTableLayout.cornerRadius
    outline.borderWidth = 2
    outline.zPosition = 1
    outline.isHidden = true
    layer?.addSublayer(outline)
    selectionObservation = presentation.$selected.sink { [weak self] selected in
      self?.outline.isHidden = !selected
    }

    gridView.onResizeBegin = { [weak self] in
      guard let self else { return }
      columnGesture = (attachment.table, (presentation.editor as? ListTextView)?.documentRevision)
    }
    gridView.onResizeCancel = { [weak self] in self?.cancelColumnResize() }

    gridView.onCellClick = { [weak self] pos, shift in
      self?.handleCellClick(pos, extending: shift)
    }
    gridView.onDragSelection = { [weak self] range in
      self?.handleDragSelection(range)
    }
    gridView.onColumnResize = { [weak self] col, width, finished in
      self?.handleColumnResize(col: col, width: width, finished: finished)
    }
    gridView.onColumnReset = { [weak self] col in
      self?.handleColumnReset(col: col)
    }
    gridView.onHoverChanged = { [weak self] windowLocation in
      guard let self, self.attachment.isEditable else { return }
      self.updateHoverRegion(at: self.convert(windowLocation, from: nil))
    }

    refreshLayout()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  // Tables crossing the viewport only need their grid. Build the controls
  // when the pointer or keyboard first enters the table.
  private var controlsInstalled = false
  private func prepareControls() {
    guard !controlsInstalled else { return }
    controlsInstalled = true
    tableCaption.font = NSFont.systemFont(ofSize: 11, weight: .medium)
    tableCaption.textColor = .tertiaryLabelColor
    tableCaption.isHidden = true
    addSubview(tableCaption)

    func styleRail(_ btn: HaruTableRailButton, kind: HaruTableRailButton.Kind, symbol: String, tooltip: String, action: Selector) {
      btn.kind = kind
      btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
        .withSymbolConfiguration(.init(pointSize: 10.5, weight: .medium))
      btn.haruTip = HaruTooltipContent(title: tooltip)
      btn.target = self
      btn.action = action
      btn.isHidden = true
      btn.onPressChanged = { [weak self] pressed in
        self?.interaction.pressedControl = pressed ? kind : nil
      }
      addSubview(btn)
    }
    styleRail(menuButton, kind: .menu, symbol: "ellipsis", tooltip: "Table options", action: #selector(openTableMenu(_:)))
    styleRail(addRowButton, kind: .addRow, symbol: "plus", tooltip: "Add row below", action: #selector(appendRowAction(_:)))
    styleRail(addColButton, kind: .addCol, symbol: "plus", tooltip: "Add column on right", action: #selector(appendColumnAction(_:)))
    positionControls()
  }

  // Most tables fit the editor. Mount the horizontal clip only for
  // overflow or before editing, so a resize never reparents a focused field.
  private func installScrollView() {
    guard scrollView == nil else { return }
    let scrollView = HaruEmbeddedScrollView(policy: .table)
    self.scrollView = scrollView
    scrollView.documentView = gridView
    addSubview(scrollView, positioned: .below, relativeTo: nil)
    scrollView.contentView.postsBoundsChangedNotifications = true
    scrollObserver = NotificationCenter.default.addObserver(
      forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in self?.updateOverflowFades() }
    }
    leftFade.isHidden = true
    rightFade.isHidden = true
    layer?.addSublayer(leftFade)
    layer?.addSublayer(rightFade)
  }

  private func makeCellEditor() -> HaruTableCellEditor {
    let tv = HaruTableCellEditor(usingTextLayoutManager: true)
    tv.tableAttachment = attachment
    tv.drawsBackground = false
    tv.isRichText = true
    tv.importsGraphics = false
    tv.allowsUndo = false
    tv.isAutomaticQuoteSubstitutionEnabled = false
    tv.isAutomaticDashSubstitutionEnabled = false
    tv.textContainer?.lineFragmentPadding = 0
    tv.textContainer?.widthTracksTextView = true
    tv.isVerticallyResizable = true
    tv.delegate = self
    tv.onTab = { [weak self] shift in self?.navigateTab(backward: shift) }
    tv.onReturn = { [weak self] shift, cmd in self?.handleReturn(shift: shift, command: cmd) }
    tv.onArrowCross = { [weak self] dr, dc in self?.navigateArrow(dRow: dr, dCol: dc) ?? false }
    tv.onEscape = { [weak self] in self?.exitCellEditingToSelection() }
    tv.onSelectAllTable = { [weak self] in self?.selectWholeTable() }
    tv.onHistory = { [weak self] in self?.performTableHistory(redo: $0) }
    tv.onRectangularPaste = { [weak self] grid in
      self?.pasteCells(grid) ?? false
    }
    gridView.addSubview(tv)
    return tv
  }

  private var tableViewportWidth: CGFloat {
    let rightReserve = HaruTableLayout.rightReserve(editable: attachment.isEditable)
    return max(180, floor(bounds.width) - rightReserve)
  }

  /// Synchronously recomputes table column/row geometry and positions subviews.
  /// Call before focusing newly inserted cells so `cellRect` is never stale.
  func recomputeLayoutNow() {
    let viewportW = tableViewportWidth
    let measured = attachment.measureAttachment(.init(lineWidth: bounds.width, font: attachment.baseFont))
    measurement = measured
    let tableW = attachment.layout.totalWidth
    let tableH = attachment.layout.totalHeight
    let topY = measured.content.minY

    let overflowing = tableW > viewportW + 0.5
    if overflowing && bounds.width > 0 { installScrollView() }
    let viewport = NSRect(x: 0, y: topY, width: viewportW, height: tableH)
    if let scrollView {
      scrollView.frame = viewport
      scrollView.hasHorizontalScroller = overflowing
      gridView.frame = NSRect(x: 0, y: 0, width: max(viewportW, tableW), height: tableH)
    } else {
      gridView.frame = viewport
    }

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    outline.frame = measured.content
    outline.borderColor = NSColor.controlAccentColor.cgColor
    CATransaction.commit()
    if controlsInstalled { positionControls() }
    updateControlVisibility()
    updateOverflowFades()

    if isEditingCell, let cell = activeCell {
      positionCellEditor(at: cell)
    }
    gridView.needsDisplay = true
  }

  private func positionControls() {
    let tableH = attachment.layout.totalHeight
    let topY = attachment.isEditable ? HaruTableLayout.topRailHeight : 0
    let visibleRight = min(tableViewportWidth, attachment.layout.totalWidth)
    // Top bar: strictly above header row (y: 0..<topRailHeight)
    tableCaption.frame = NSRect(x: 2, y: 3, width: 64, height: 15)
    menuButton.frame = NSRect(x: max(68, visibleRight - 26), y: 2, width: 26, height: 18)
    // Right rail: strictly outside right border of table
    addColButton.frame = NSRect(
      x: visibleRight + HaruTableLayout.rightRailGap,
      y: topY,
      width: HaruTableLayout.rightRailWidth,
      height: min(tableH, max(0, bounds.height - topY))
    )
    // Bottom rail: strictly below last row of table
    addRowButton.frame = NSRect(
      x: 0,
      y: topY + tableH + HaruTableLayout.bottomRailGap,
      width: visibleRight,
      height: HaruTableLayout.bottomRailHeight
    )
  }

  private func updateControlVisibility() {
    let editable = attachment.isEditable
    let region = interaction.hoveredRegion
    let interacting = interaction.pressedControl != nil || interaction.menuPresented
      || interaction.resizingColumn != nil
    let menuVisible = editable && (region != nil || interacting || isEditingCell || cellSelection != nil)
    let columnVisible = editable && (region == .rightEdge || interaction.pressedControl == .addCol)
    let rowVisible = editable && (region == .bottomEdge || interaction.pressedControl == .addRow)
    guard controlsInstalled || menuVisible else { return }
    prepareControls()
    tableCaption.isHidden = !menuVisible
    menuButton.updateChrome()
    addRowButton.updateChrome()
    addColButton.updateChrome()
    menuButton.isHidden = !menuVisible
    addColButton.isHidden = !columnVisible
    addRowButton.isHidden = !rowVisible
  }

  private func updateOverflowFades() {
    guard let scrollView, bounds.width > 0 else { return }
    let viewportW = tableViewportWidth
    let topY: CGFloat = attachment.isEditable ? HaruTableLayout.topRailHeight : 0
    let tableH = min(attachment.layout.totalHeight, max(0, bounds.height - topY))
    let contentW = attachment.layout.totalWidth
    let offsetX = scrollView.contentView.bounds.origin.x
    let fadeWidth: CGFloat = 18
    let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let base = isDark ? NSColor(white: 0.11, alpha: 1) : NSColor(white: 0.98, alpha: 1)
    let showLeft = offsetX > 0.5 && attachment.isEditable
    let showRight = attachment.isEditable && offsetX + viewportW < contentW - 0.5
    if !showLeft && !showRight && leftFade.isHidden && rightFade.isHidden { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    leftFade.frame = CGRect(x: 0, y: topY, width: fadeWidth, height: tableH)
    rightFade.frame = CGRect(x: max(0, viewportW - fadeWidth), y: topY, width: fadeWidth, height: tableH)
    leftFade.isHidden = !showLeft
    rightFade.isHidden = !showRight
    leftFade.colors = [base.cgColor, base.withAlphaComponent(0).cgColor]
    leftFade.startPoint = CGPoint(x: 0, y: 0.5)
    leftFade.endPoint = CGPoint(x: 1, y: 0.5)
    rightFade.colors = [base.withAlphaComponent(0).cgColor, base.cgColor]
    rightFade.startPoint = CGPoint(x: 0, y: 0.5)
    rightFade.endPoint = CGPoint(x: 1, y: 0.5)
    CATransaction.commit()
  }

  override func layout() {
    super.layout()
    recomputeLayoutNow()
  }

  func refreshLayout() {
    needsLayout = true
    gridView.activeCell = activeCell
    gridView.cellSelection = cellSelection
    gridView.editingCell = isEditingCell ? activeCell : nil
    gridView.needsDisplay = true
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    // AppKit tracks .inVisibleRect automatically as the document scrolls.
    guard trackingAreaRef == nil else { return }
    let area = NSTrackingArea(
      rect: .zero,
      options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingAreaRef = area
  }

  override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    updateHoverRegion(with: event)
  }

  override func mouseMoved(with event: NSEvent) {
    super.mouseMoved(with: event)
    updateHoverRegion(with: event)
  }

  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    // Moving between descendants is not an exit from the composite table.
    let local = convert(event.locationInWindow, from: nil)
    guard !bounds.contains(local) else { return }
    interaction.hoveredRegion = nil
  }

  private func updateHoverRegion(with event: NSEvent) {
    updateHoverRegion(at: convert(event.locationInWindow, from: nil))
  }

  private func updateHoverRegion(at point: NSPoint) {
    guard attachment.isEditable else {
      interaction.hoveredRegion = nil
      return
    }
    guard bounds.contains(point), let measurement, measurement.controls.contains(point),
      window?.interaction.permits(.activate, self) != false else {
      interaction.hoveredRegion = nil
      return
    }
    let topY = measurement.content.minY
    prepareControls()
    let menuHit = menuButton.frame.insetBy(dx: -8, dy: -4)
    let topBand = NSRect(x: 0, y: 0, width: measurement.content.width, height: topY)
    let rightHit = addColButton.frame.insetBy(dx: -6, dy: 0)
    let bottomHit = addRowButton.frame.insetBy(dx: 0, dy: -6)
    let next: HoverRegion?
    if rightHit.contains(point) {
      next = .rightEdge
    } else if bottomHit.contains(point) {
      next = .bottomEdge
    } else if menuHit.contains(point) || topBand.contains(point) {
      next = .topBar
    } else if measurement.interaction.contains(point) {
      next = .cells
    } else {
      next = nil
    }
    if next != interaction.hoveredRegion {
      interaction.hoveredRegion = next
    }
  }

  // MARK: - Column Resizing

  private func cancelColumnResize() {
    guard columnGesture != nil else { return }
    columnGesture = nil
    interaction.resizingColumn = nil
    isResizingColumn = false
    attachment.layout.restoreWidths(attachment.table.widths)
    recomputeLayoutNow()
  }

  private func handleColumnResize(col: Int, width: CGFloat, finished: Bool) {
    let editor = presentation.editor as? ListTextView
    guard let gesture = columnGesture, gesture.table == attachment.table,
      gesture.revision == editor?.documentRevision, attachment.isEditable,
      editor?.isEditable != false, editor?.hasMarkedText() != true,
      window?.interaction.permits(.activate, self) != false else {
      cancelColumnResize()
      return
    }
    if finished { columnGesture = nil }
    isResizingColumn = !finished
    interaction.resizingColumn = finished ? nil : col
    attachment.layout.setManualWidth(width, forColumn: col)
    recomputeLayoutNow()
    if finished {
      commitTableMutation(attachment.table)
      attachment.onReflow?()
    }
  }

  private func handleColumnReset(col: Int) {
    guard attachment.isEditable else { return }
    attachment.layout.resetManualWidth(forColumn: col)
    commitTableMutation(attachment.table)
    recomputeLayoutNow()
    attachment.onReflow?()
  }

  // MARK: - Cell Selection & Editing

  private func handleCellClick(_ pos: HaruTableCellPos, extending: Bool) {
    if extending, let anchor = cellSelection?.anchor ?? activeCell {
      commitCellIfNeeded()
      isEditingCell = false
      cellEditor.isHidden = true
      activeCell = pos
      cellSelection = HaruTableCellRange(anchor: anchor, focus: pos)
      window?.makeFirstResponder(self)
      refreshLayout()
      return
    }
    beginEditing(cell: pos)
  }

  private func handleDragSelection(_ range: HaruTableCellRange) {
    commitCellIfNeeded()
    isEditingCell = false
    cellEditor.isHidden = true
    activeCell = range.focus
    cellSelection = range
    window?.makeFirstResponder(self)
    refreshLayout()
  }

  func beginEditing(cell pos: HaruTableCellPos, initialText: String? = nil) {
    guard attachment.isEditable else {
      activeCell = pos
      cellSelection = HaruTableCellRange(anchor: pos, focus: pos)
      refreshLayout()
      return
    }
    commitCellIfNeeded()
    let clampedRow = max(0, min(attachment.table.totalRowCount - 1, pos.row))
    let clampedCol = max(0, min(attachment.table.columnCount - 1, pos.col))
    let target = HaruTableCellPos(row: clampedRow, col: clampedCol)
    activeCell = target
    cellSelection = nil
    isEditingCell = true

    if scrollView == nil {
      installScrollView()
      recomputeLayoutNow()
    }
    // Ensure layout is up-to-date before positioning editor (critical right after add-col/add-row).
    if attachment.layout.columnWidths.count != attachment.table.columnCount
      || attachment.layout.rowHeights.count != attachment.table.totalRowCount
    {
      recomputeLayoutNow()
    }

    let isHeader = target.row == 0
    let font = HaruDocumentTypography.tableFont(header: isHeader, base: attachment.baseFont)
    let pStyle = NSMutableParagraphStyle()
    pStyle.alignment = attachment.table.alignments[target.col].textAlignment
    pStyle.minimumLineHeight = round(20 * HaruDocumentTypography.scale(for: attachment.baseFont))
    pStyle.lineHeightMultiple = 1.2

    cellEditor.font = font
    cellEditor.textColor = .labelColor
    cellEditor.defaultParagraphStyle = pStyle
    let baseAttrs: [NSAttributedString.Key: Any] = [
      .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: pStyle,
    ]
    cellEditor.typingAttributes = baseAttrs
    cellEditor.placeholderText = isHeader ? "Header" : nil
    let rendered: NSAttributedString
    if let initialText {
      rendered = NSAttributedString(string: initialText, attributes: baseAttrs)
    } else {
      rendered = HaruTableBlock.renderCellAttributed(
        attachment.table.cell(row: target.row, col: target.col),
        isHeader: isHeader,
        alignment: attachment.table.alignments[target.col],
        baseFont: attachment.baseFont
      )
    }
    cellEditor.textStorage?.setAttributedString(rendered)
    cellEditor.isHidden = false
    positionCellEditor(at: target)

    // Scroll horizontally if the target cell is outside the visible viewport.
    let cellRect = attachment.layout.cellRect(row: target.row, col: target.col)
    gridView.scrollToVisible(cellRect.insetBy(dx: -8, dy: 0))

    window?.makeFirstResponder(cellEditor)
    cellEditor.setSelectedRange(NSRange(location: (cellEditor.string as NSString).length, length: 0))
    refreshLayout()
  }

  private func positionCellEditor(at pos: HaruTableCellPos) {
    let rect = attachment.layout.cellRect(row: pos.row, col: pos.col)
    let inset = rect.insetBy(dx: HaruTableLayout.horizontalPadding, dy: HaruTableLayout.verticalPadding)
    cellEditor.frame = NSRect(
      x: inset.minX,
      y: inset.minY,
      width: max(24, inset.width),
      height: max(18, inset.height)
    )
    cellEditor.textContainer?.containerSize = NSSize(width: max(24, inset.width), height: .greatestFiniteMagnitude)
  }

  private func commitCellIfNeeded() {
    guard isEditingCell, let pos = activeCell else { return }
    let edited = HaruTableBlock.cellFromAttributed(cellEditor.attributedString())
    let current = attachment.table.cell(row: pos.row, col: pos.col)
    if edited != current {
      let updated = attachment.table.updatingCell(row: pos.row, col: pos.col, cell: edited)
      commitTableMutation(updated)
    }
  }

  private func commitTableMutation(_ updated: HaruTableBlock) {
    guard attachment.isEditable else { return }
    var updated = updated
    let widths = attachment.layout.manualWidths.filter { $0.key < updated.columnCount }
    updated.widths = widths.isEmpty ? nil : widths
    guard updated != attachment.table else { return }
    // Capture all interaction state before committing so committing a cell
    // never clears the active cell, cell selection or control ownership.
    let retainedCell = activeCell
    let retainedSelection = cellSelection
    let wasEditing = isEditingCell
    attachment.onCommit?(updated)
    if attachment.table != updated { attachment.layout.restoreWidths(attachment.table.widths) }
    recomputeLayoutNow()
    activeCell = retainedCell
    cellSelection = retainedSelection
    isEditingCell = wasEditing
    refreshLayout()
  }

  func textDidChange(_ notification: Notification) {
    // Live-redraw placeholder state as user types in an empty header cell.
    cellEditor.needsDisplay = true
  }

  func textDidEndEditing(_ notification: Notification) {
    commitCellIfNeeded()
    isEditingCell = false
    cellEditor.isHidden = true
    // Retain the active cell while the pointer interacts with table controls.
    // Explicit exits (Escape, Cmd+Return, leaving the table) clear it.
    refreshLayout()
  }

  // MARK: - Keyboard Navigation

  private func navigateTab(backward: Bool) {
    guard attachment.isEditable else { return }
    guard let pos = activeCell else { return }
    commitCellIfNeeded()
    let cols = attachment.table.columnCount
    let rows = attachment.table.totalRowCount
    if backward {
      if pos.col > 0 {
        beginEditing(cell: HaruTableCellPos(row: pos.row, col: pos.col - 1))
      } else if pos.row > 0 {
        beginEditing(cell: HaruTableCellPos(row: pos.row - 1, col: cols - 1))
      } else {
        exitTable(.above)
      }
    } else {
      if pos.col + 1 < cols {
        beginEditing(cell: HaruTableCellPos(row: pos.row, col: pos.col + 1))
      } else if pos.row + 1 < rows {
        beginEditing(cell: HaruTableCellPos(row: pos.row + 1, col: 0))
      } else {
        // Tab in final cell appends a new row and focuses its first cell.
        let updated = attachment.table.insertingRow(at: rows)
        commitTableMutation(updated)
        beginEditing(cell: HaruTableCellPos(row: rows, col: 0))
      }
    }
  }

  private func handleReturn(shift: Bool, command: Bool) {
    if command {
      commitCellIfNeeded()
      exitTable(.below)
      return
    }
    if shift {
      cellEditor.insertText("\n", replacementRange: cellEditor.selectedRange())
      return
    }
    guard let pos = activeCell else { return }
    commitCellIfNeeded()
    if pos.row + 1 < attachment.table.totalRowCount {
      beginEditing(cell: HaruTableCellPos(row: pos.row + 1, col: pos.col))
    } else {
      exitTable(.below)
    }
  }

  private func exitTable(_ destination: TableFocusHandoff) {
    isEditingCell = false
    cellEditor.isHidden = true
    activeCell = nil
    cellSelection = nil
    refreshLayout()
    attachment.onHandoff?(destination)
  }

  private func navigateArrow(dRow: Int, dCol: Int) -> Bool {
    guard let pos = activeCell, attachment.isEditable else { return false }
    let nextRow = pos.row + dRow
    let nextCol = pos.col + dCol
    guard (0..<attachment.table.columnCount).contains(nextCol) else { return false }
    if !(0..<attachment.table.totalRowCount).contains(nextRow) {
      commitCellIfNeeded()
      exitTable(nextRow >= attachment.table.totalRowCount ? .below : .above)
    } else {
      beginEditing(cell: HaruTableCellPos(row: nextRow, col: nextCol))
    }
    return true
  }

  private func exitCellEditingToSelection() {
    commitCellIfNeeded()
    isEditingCell = false
    cellEditor.isHidden = true
    if let pos = activeCell {
      cellSelection = HaruTableCellRange(anchor: pos, focus: pos)
    }
    window?.makeFirstResponder(self)
    refreshLayout()
  }

  private func selectWholeTable() {
    commitCellIfNeeded()
    isEditingCell = false
    cellEditor.isHidden = true
    cellSelection = HaruTableCellRange(
      anchor: HaruTableCellPos(row: 0, col: 0),
      focus: HaruTableCellPos(row: attachment.table.totalRowCount - 1, col: attachment.table.columnCount - 1)
    )
    window?.makeFirstResponder(self)
    refreshLayout()
  }

  private func pasteCells(_ grid: [[HaruTableCell]]) -> Bool {
    guard attachment.isEditable else { return false }
    let origin = cellSelection.map { HaruTableCellPos(row: $0.minRow, col: $0.minCol) }
      ?? activeCell
      ?? HaruTableCellPos(row: 0, col: 0)
    isEditingCell = false
    cellEditor.isHidden = true
    let isMultiCellSelection = cellSelection.map { ($0.maxRow > $0.minRow) || ($0.maxCol > $0.minCol) } ?? false
    let updated: HaruTableBlock
    let nextSelection: HaruTableCellRange
    if isMultiCellSelection, let sel = cellSelection {
      // Explicit multi-cell rectangle: tile/clip strictly within the selected rectangle.
      updated = attachment.table.pastingCells(
        grid,
        into: (minRow: sel.minRow, maxRow: sel.maxRow, minCol: sel.minCol, maxCol: sel.maxCol)
      )
      nextSelection = sel
    } else {
      updated = attachment.table.pastingCells(grid, atRow: origin.row, col: origin.col)
      nextSelection = HaruTableCellRange(
        anchor: origin,
        focus: HaruTableCellPos(
          row: min(updated.totalRowCount - 1, origin.row + grid.count - 1),
          col: min(updated.columnCount - 1, origin.col + (grid.map(\.count).max() ?? 1) - 1)
        )
      )
    }
    commitTableMutation(updated)
    cellSelection = nextSelection
    window?.makeFirstResponder(self)
    refreshLayout()
    return true
  }

  // MARK: - Cell Selection Keyboard & Clipboard Commands

  override func keyDown(with event: NSEvent) {
    guard let sel = cellSelection else {
      super.keyDown(with: event)
      return
    }
    let shift = event.modifierFlags.contains(.shift)
    let cmd = event.modifierFlags.contains(.command)
    switch event.keyCode {
    case 51, 117: // Delete / Forward Delete
      if attachment.isEditable {
        commitTableMutation(attachment.table.clearing(sel))
      }
    case 53: // Escape never creates a paragraph.
      exitTable(.escape)
    case 36, 76: // Return -> edit focused cell (or Cmd+Return to exit below)
      if cmd {
        exitTable(.below)
      } else {
        beginEditing(cell: sel.focus)
      }
    case 48: // Tab
      activeCell = sel.focus
      navigateTab(backward: shift)
    case 123, 124, 125, 126: // Left, Right, Down, Up
      let dr = event.keyCode == 125 ? 1 : (event.keyCode == 126 ? -1 : 0)
      let dc = event.keyCode == 124 ? 1 : (event.keyCode == 123 ? -1 : 0)
      let nextRow = sel.focus.row + dr
      let nextCol = sel.focus.col + dc
      if !shift && nextRow < 0 {
        exitTable(.above)
        return
      }
      if !shift && nextRow >= attachment.table.totalRowCount {
        exitTable(.below)
        return
      }
      let clamped = HaruTableCellPos(
        row: max(0, min(attachment.table.totalRowCount - 1, nextRow)),
        col: max(0, min(attachment.table.columnCount - 1, nextCol))
      )
      activeCell = clamped
      cellSelection = HaruTableCellRange(anchor: shift ? sel.anchor : clamped, focus: clamped)
      gridView.scrollToVisible(attachment.layout.cellRect(row: clamped.row, col: clamped.col).insetBy(dx: -8, dy: 0))
      refreshLayout()
    default:
      if !cmd, !event.modifierFlags.contains(.control),
        let chars = event.characters, !chars.isEmpty,
        chars.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F })
      {
        beginEditing(cell: sel.focus, initialText: chars)
      } else {
        super.keyDown(with: event)
      }
    }
  }

  func performTableHistory(redo: Bool) {
    guard attachment.isEditable, let responder = window?.firstResponder,
      responder === self || (isEditingCell && responder === cellEditor && !cellEditor.hasMarkedText())
    else { return }
    // Retiring the cell before replay prevents a later end-edit notification
    // from writing the old draft back over the restored table payload.
    commitCellIfNeeded()
    exitTable(redo ? .redo : .undo)
  }

  @objc func undo(_ sender: Any?) { performTableHistory(redo: false) }
  @objc func redo(_ sender: Any?) { performTableHistory(redo: true) }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if window?.firstResponder === self, event.type == .keyDown {
      let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
      if mods == .command, event.keyCode == 36 || event.keyCode == 76 {
        if !event.isARepeat { exitTable(.below) }
        return true
      }
      if event.charactersIgnoringModifiers?.lowercased() == "z", mods == .command || mods == [.command, .shift] {
        performTableHistory(redo: mods.contains(.shift))
        return true
      }
    }
    return super.performKeyEquivalent(with: event)
  }

  @objc func copy(_ sender: Any?) {
    guard let table = attachment.table.selected(cellSelection) else { return }
    let item = Formatting.clipboardItem(table.attributedPayload())
    let board = attachment.editorBoard
    board.clearContents()
    board.writeObjects([item])
  }

  @objc func cut(_ sender: Any?) {
    copy(sender)
    if let sel = cellSelection, attachment.isEditable {
      commitTableMutation(attachment.table.clearing(sel))
    }
  }

  @objc func paste(_ sender: Any?) {
    guard attachment.isEditable, let item = attachment.editorBoard.pasteboardItems?.first else { return }
    if let grid = TableClipboard.cells(from: item, editingText: false) { _ = pasteCells(grid) }
  }

  // MARK: - Contextual Row / Column / Alignment Menu

  @objc private func appendRowAction(_ sender: Any?) {
    guard attachment.isEditable else { return }
    commitCellIfNeeded()
    let nextRow = attachment.table.totalRowCount
    commitTableMutation(attachment.table.insertingRow(at: nextRow))
    beginEditing(cell: HaruTableCellPos(row: nextRow, col: 0))
  }

  @objc private func appendColumnAction(_ sender: Any?) {
    guard attachment.isEditable else { return }
    commitCellIfNeeded()
    let nextCol = attachment.table.columnCount
    attachment.layout.adjustManualWidthsForColumnInsert(at: nextCol)
    commitTableMutation(attachment.table.insertingColumn(at: nextCol))
    beginEditing(cell: HaruTableCellPos(row: 0, col: nextCol))
  }

  private let tableDropdown = EditorDropdown()

  @objc private func openTableMenu(_ sender: NSButton) {
    commitCellIfNeeded()
    interaction.menuPresented = true
    let pos = activeCell ?? cellSelection?.focus ?? HaruTableCellPos(row: 1, col: 0)
    let menu = NSMenu()
    func add(_ title: String, _ action: Selector, enabled: Bool = true) {
      let item = NSMenuItem(title: title, action: enabled ? action : nil, keyEquivalent: "")
      item.target = self
      item.representedObject = pos
      menu.addItem(item)
    }
    add("Insert Row Above", #selector(menuInsertRowAbove(_:)), enabled: pos.row >= 1)
    add("Insert Row Below", #selector(menuInsertRowBelow(_:)))
    add("Move Row Up", #selector(menuMoveRowUp(_:)), enabled: pos.row >= 2)
    add("Move Row Down", #selector(menuMoveRowDown(_:)), enabled: pos.row >= 1 && pos.row + 1 < attachment.table.totalRowCount)
    add("Delete Row", #selector(menuDeleteRow(_:)), enabled: pos.row >= 1 && attachment.table.rows.count > 1)
    menu.addItem(.separator())
    add("Insert Column Left", #selector(menuInsertColLeft(_:)))
    add("Insert Column Right", #selector(menuInsertColRight(_:)))
    add("Move Column Left", #selector(menuMoveColLeft(_:)), enabled: pos.col > 0)
    add("Move Column Right", #selector(menuMoveColRight(_:)), enabled: pos.col + 1 < attachment.table.columnCount)
    add("Delete Column", #selector(menuDeleteCol(_:)), enabled: attachment.table.columnCount > 1)
    menu.addItem(.separator())
    add("Align Column Left", #selector(menuAlignLeft(_:)))
    add("Align Column Center", #selector(menuAlignCenter(_:)))
    add("Align Column Right", #selector(menuAlignRight(_:)))
    menu.addItem(.separator())
    add("Copy as Markdown", #selector(menuCopyMarkdown(_:)))
    add("Copy as TSV", #selector(menuCopyTSV(_:)))
    menu.addItem(.separator())
    add("Delete Table", #selector(menuDeleteTable(_:)))
    tableDropdown.show(menu, from: sender) { [weak self] in
      self?.interaction.menuPresented = false
    }
  }

  private func menuPos(_ sender: NSMenuItem) -> HaruTableCellPos {
    (sender.representedObject as? HaruTableCellPos) ?? HaruTableCellPos(row: 1, col: 0)
  }

  @objc private func menuInsertRowAbove(_ s: NSMenuItem) { commitTableMutation(attachment.table.insertingRow(at: menuPos(s).row)) }
  @objc private func menuInsertRowBelow(_ s: NSMenuItem) { commitTableMutation(attachment.table.insertingRow(at: menuPos(s).row + 1)) }
  @objc private func menuMoveRowUp(_ s: NSMenuItem) { let r = menuPos(s).row; commitTableMutation(attachment.table.movingRow(from: r, to: r - 1)) }
  @objc private func menuMoveRowDown(_ s: NSMenuItem) { let r = menuPos(s).row; commitTableMutation(attachment.table.movingRow(from: r, to: r + 1)) }
  @objc private func menuDeleteRow(_ s: NSMenuItem) { commitTableMutation(attachment.table.deletingRow(at: menuPos(s).row)) }
  @objc private func menuInsertColLeft(_ s: NSMenuItem) {
    guard attachment.isEditable else { return }
    let idx = menuPos(s).col
    attachment.layout.adjustManualWidthsForColumnInsert(at: idx)
    commitTableMutation(attachment.table.insertingColumn(at: idx))
  }
  @objc private func menuInsertColRight(_ s: NSMenuItem) {
    guard attachment.isEditable else { return }
    let idx = menuPos(s).col + 1
    attachment.layout.adjustManualWidthsForColumnInsert(at: idx)
    commitTableMutation(attachment.table.insertingColumn(at: idx))
  }
  @objc private func menuMoveColLeft(_ s: NSMenuItem) {
    guard attachment.isEditable else { return }
    let c = menuPos(s).col
    attachment.layout.adjustManualWidthsForColumnMove(from: c, to: c - 1)
    commitTableMutation(attachment.table.movingColumn(from: c, to: c - 1))
  }
  @objc private func menuMoveColRight(_ s: NSMenuItem) {
    guard attachment.isEditable else { return }
    let c = menuPos(s).col
    attachment.layout.adjustManualWidthsForColumnMove(from: c, to: c + 1)
    commitTableMutation(attachment.table.movingColumn(from: c, to: c + 1))
  }
  @objc private func menuDeleteCol(_ s: NSMenuItem) {
    guard attachment.isEditable else { return }
    let c = menuPos(s).col
    attachment.layout.adjustManualWidthsForColumnDelete(at: c)
    commitTableMutation(attachment.table.deletingColumn(at: c))
  }
  @objc private func menuAlignLeft(_ s: NSMenuItem) { commitTableMutation(attachment.table.settingAlignment(.left, forColumn: menuPos(s).col)) }
  @objc private func menuAlignCenter(_ s: NSMenuItem) { commitTableMutation(attachment.table.settingAlignment(.center, forColumn: menuPos(s).col)) }
  @objc private func menuAlignRight(_ s: NSMenuItem) { commitTableMutation(attachment.table.settingAlignment(.right, forColumn: menuPos(s).col)) }
  @objc private func menuCopyMarkdown(_ s: NSMenuItem) {
    let board = attachment.editorBoard
    board.clearContents()
    board.setString(attachment.table.toMarkdown(), forType: .string)
  }
  @objc private func menuCopyTSV(_ s: NSMenuItem) {
    let board = attachment.editorBoard
    board.clearContents()
    board.setString(attachment.table.toTSV(), forType: .string)
  }
  @objc private func menuDeleteTable(_ s: NSMenuItem) {
    guard attachment.isEditable else { return }
    isEditingCell = false
    cellEditor.isHidden = true
    attachment.onDeleteTable?()
  }

  deinit {
    if let scrollObserver {
      NotificationCenter.default.removeObserver(scrollObserver)
    }
  }
}

/// Lightweight custom-drawn canvas for table cells — draws only rows intersecting `dirtyRect`,
/// supports column boundary drag resizing, rectangular drag selection, and calm focus/selection states.
@MainActor
private final class HaruTableGridCanvas: NSView {
  unowned let attachment: HaruTableAttachment
  var activeCell: HaruTableCellPos?
  var cellSelection: HaruTableCellRange?
  var editingCell: HaruTableCellPos?

  var onCellClick: ((HaruTableCellPos, Bool) -> Void)?
  var onDragSelection: ((HaruTableCellRange) -> Void)?
  var onResizeBegin: (() -> Void)?
  var onResizeCancel: (() -> Void)?
  var onColumnResize: ((Int, CGFloat, Bool) -> Void)?
  var onColumnReset: ((Int) -> Void)?

  var onHoverChanged: ((NSPoint) -> Void)?
  private var hoveredCell: HaruTableCellPos?
  private var hoveredDivider: Int?
  private var draggingDivider: Int?
  private var dragStartX: CGFloat = 0
  private var dragStartColWidth: CGFloat = 0
  private var dragAnchorCell: HaruTableCellPos?
  private var didDragAcrossCells = false
  private var trackingAreaRef: NSTrackingArea?

  override var isFlipped: Bool { true }

  init(attachment: HaruTableAttachment) {
    self.attachment = attachment
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    // AppKit tracks .inVisibleRect automatically as the document scrolls.
    guard trackingAreaRef == nil else { return }
    let area = NSTrackingArea(
      rect: .zero,
      options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingAreaRef = area
  }

  override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    onHoverChanged?(event.locationInWindow)
  }

  override func mouseMoved(with event: NSEvent) {
    onHoverChanged?(event.locationInWindow)
    let local = convert(event.locationInWindow, from: nil)
    let nextDivider = attachment.isEditable ? attachment.layout.hitTestColumnDivider(at: local) : nil
    let nextCell = nextDivider == nil ? attachment.layout.hitTestCell(at: local) : nil

    if nextDivider != hoveredDivider {
      hoveredDivider = nextDivider
      if nextDivider != nil {
        NSCursor.resizeLeftRight.set()
      } else {
        NSCursor.arrow.set()
      }
      needsDisplay = true
    }
    if nextCell != hoveredCell {
      hoveredCell = nextCell
      needsDisplay = true
    }
  }

  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    onHoverChanged?(event.locationInWindow)
    if hoveredDivider != nil {
      hoveredDivider = nil
      NSCursor.arrow.set()
      needsDisplay = true
    }
    if hoveredCell != nil {
      hoveredCell = nil
      needsDisplay = true
    }
  }

  override func mouseDown(with event: NSEvent) {
    let local = convert(event.locationInWindow, from: nil)
    if attachment.isEditable, let divider = attachment.layout.hitTestColumnDivider(at: local) {
      let col = divider - 1
      if event.clickCount == 2 {
        onColumnReset?(col)
        return
      }
      guard window?.interaction.permits(.beginDrag, self) != false else { return }
      window?.interaction.capture(self) { [weak self] in
        guard let self, self.draggingDivider != nil else { return }
        self.draggingDivider = nil
        NSCursor.pop()
        self.onResizeCancel?()
        self.needsDisplay = true
      }
      onResizeBegin?()
      draggingDivider = divider
      dragStartX = local.x
      dragStartColWidth = col < attachment.layout.columnWidths.count
        ? attachment.layout.columnWidths[col]
        : HaruTableLayout.minColumnWidth
      NSCursor.resizeLeftRight.push()
      needsDisplay = true
      return
    }

    if let pos = attachment.layout.hitTestCell(at: local) {
      let shift = event.modifierFlags.contains(.shift)
      if shift {
        onCellClick?(pos, true)
      } else {
        dragAnchorCell = pos
        didDragAcrossCells = false
      }
    }
  }

  override func mouseDragged(with event: NSEvent) {
    let local = convert(event.locationInWindow, from: nil)
    if let divider = draggingDivider {
      let col = divider - 1
      let delta = local.x - dragStartX
      let nextW = max(HaruTableLayout.minColumnWidth, dragStartColWidth + delta)
      onColumnResize?(col, nextW, false)
      return
    }
    if let anchor = dragAnchorCell, let current = attachment.layout.hitTestCell(at: local) {
      if current != anchor || didDragAcrossCells {
        didDragAcrossCells = true
        onDragSelection?(HaruTableCellRange(anchor: anchor, focus: current))
      }
    }
  }

  override func mouseUp(with event: NSEvent) {
    let local = convert(event.locationInWindow, from: nil)
    if let divider = draggingDivider {
      let col = divider - 1
      let delta = local.x - dragStartX
      let nextW = max(HaruTableLayout.minColumnWidth, dragStartColWidth + delta)
      draggingDivider = nil
      window?.interaction.releasePress(self)
      NSCursor.pop()
      onColumnResize?(col, nextW, true)
      needsDisplay = true
      return
    }
    if let anchor = dragAnchorCell {
      dragAnchorCell = nil
      if !didDragAcrossCells {
        onCellClick?(anchor, false)
      }
      didDragAcrossCells = false
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    let layout = attachment.layout
    let table = attachment.table
    guard layout.totalWidth > 0, layout.totalHeight > 0 else { return }

    let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let pixel = 1.0 / max(1.0, window?.backingScaleFactor ?? 2.0)
    let outer = NSRect(x: 0, y: 0, width: layout.totalWidth, height: layout.totalHeight)
    let borderColor = isDark ? NSColor.white.withAlphaComponent(0.13) : NSColor.black.withAlphaComponent(0.11)
    let headerFill = isDark ? NSColor.white.withAlphaComponent(0.048) : NSColor.black.withAlphaComponent(0.032)
    let hoverFill = isDark ? NSColor.white.withAlphaComponent(0.028) : NSColor.black.withAlphaComponent(0.018)

    // Differentiated, calm accent treatments (never a loud native form-input box)
    let editingFill = NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.05 : 0.03)
    let editingStroke = NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.44 : 0.36)
    let selectionFill = NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.14 : 0.095)
    let selectionStroke = NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.56 : 0.46)
    let dividerGuide = NSColor.controlAccentColor.withAlphaComponent(0.55)

    NSGraphicsContext.saveGraphicsState()
    let clipPath = NSBezierPath(
      roundedRect: outer,
      xRadius: HaruTableLayout.cornerRadius,
      yRadius: HaruTableLayout.cornerRadius
    )
    clipPath.addClip()

    let visibleRows = layout.visibleRowRange(minY: dirtyRect.minY, maxY: dirtyRect.maxY)
    let drawOptions: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine]

    for r in visibleRows {
      let isHeader = r == 0
      let ry = layout.rowY[r]
      let rh = layout.rowHeights[r]
      if isHeader {
        headerFill.setFill()
        NSRect(x: 0, y: ry, width: layout.totalWidth, height: rh).fill()
      }

      let row = table.row(at: r)
      for c in 0..<table.columnCount {
        let cellRect = layout.cellRect(row: r, col: c)
        guard cellRect.intersects(dirtyRect) else { continue }
        let pos = HaruTableCellPos(row: r, col: c)
        let isEditingThis = (editingCell == pos)
        let isSelectedThis = cellSelection?.contains(row: r, col: c) == true

        if isSelectedThis {
          selectionFill.setFill()
          cellRect.fill()
        } else if isEditingThis {
          editingFill.setFill()
          cellRect.fill()
        } else if hoveredCell == pos, draggingDivider == nil {
          hoverFill.setFill()
          cellRect.fill()
        }

        if isEditingThis { continue }

        let textRect = cellRect.insetBy(
          dx: HaruTableLayout.horizontalPadding,
          dy: HaruTableLayout.verticalPadding
        )
        let cell = row.cells[c]
        if cell.text.isEmpty {
          if isHeader {
            let pStyle = NSMutableParagraphStyle()
            pStyle.alignment = table.alignments[c].textAlignment
            let placeholderAttrs: [NSAttributedString.Key: Any] = [
              .font: HaruDocumentTypography.tableFont(header: true, base: attachment.baseFont),
              .foregroundColor: NSColor.tertiaryLabelColor.withAlphaComponent(0.75),
              .paragraphStyle: pStyle,
            ]
            ("Header" as NSString).draw(with: textRect, options: drawOptions, attributes: placeholderAttrs)
          }
          continue
        }

        let attr = layout.attributedString(
          for: cell,
          isHeader: isHeader,
          alignment: table.alignments[c],
          baseFont: attachment.baseFont
        )
        attr.draw(with: textRect, options: drawOptions, context: nil)
      }

      // Horizontal divider above row r (for r >= 1)
      if r > 0 {
        let y = floor(ry) + pixel / 2
        let line = NSBezierPath()
        line.move(to: NSPoint(x: 0, y: y))
        line.line(to: NSPoint(x: layout.totalWidth, y: y))
        borderColor.setStroke()
        line.lineWidth = pixel
        line.stroke()
      }
    }

    // Vertical column dividers
    borderColor.setStroke()
    for c in 1..<table.columnCount {
      let x = floor(layout.columnX[c]) + pixel / 2
      if x >= dirtyRect.minX - 2 && x <= dirtyRect.maxX + 2 {
        let line = NSBezierPath()
        line.move(to: NSPoint(x: x, y: max(0, dirtyRect.minY)))
        line.line(to: NSPoint(x: x, y: min(layout.totalHeight, dirtyRect.maxY)))
        line.lineWidth = pixel
        line.stroke()
      }
    }

    // Active / hovered column resize guide
    if let activeDiv = draggingDivider ?? hoveredDivider {
      let divX: CGFloat = activeDiv < layout.columnX.count ? layout.columnX[activeDiv] : (layout.totalWidth - 1)
      let guide = NSRect(x: floor(divX) - 0.5, y: 0, width: 2, height: layout.totalHeight)
      if guide.intersects(dirtyRect) {
        dividerGuide.setFill()
        guide.fill()
      }
    }

    // Calm editing cell indicator (distinct from cell selection)
    if let editing = editingCell {
      let r = layout.cellRect(row: editing.row, col: editing.col).insetBy(dx: 0.75, dy: 0.75)
      if r.intersects(dirtyRect) {
        editingStroke.setStroke()
        let ring = NSBezierPath(rect: r)
        ring.lineWidth = 1.0
        ring.stroke()
      }
    }

    // Single or rectangular multi-cell selection outline
    if let sel = cellSelection {
      let r = layout.selectionRect(for: sel).insetBy(dx: 0.75, dy: 0.75)
      if r.intersects(dirtyRect) {
        selectionStroke.setStroke()
        let ring = NSBezierPath(rect: r)
        ring.lineWidth = 1.25
        ring.stroke()
      }
    }

    NSGraphicsContext.restoreGraphicsState()

    // Outer rounded border (6px radius, crisp hairline, never clipped on right edge)
    borderColor.setStroke()
    let borderPath = NSBezierPath(
      roundedRect: outer.insetBy(dx: pixel / 2, dy: pixel / 2),
      xRadius: HaruTableLayout.cornerRadius,
      yRadius: HaruTableLayout.cornerRadius
    )
    borderPath.lineWidth = pixel
    borderPath.stroke()
  }
}
