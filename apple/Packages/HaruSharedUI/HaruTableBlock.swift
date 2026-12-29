import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

enum HaruTableAlignment: Character, Equatable, Hashable, Sendable {
  case none = "n"
  case left = "l"
  case center = "c"
  case right = "r"

  var textAlignment: NSTextAlignment {
    switch self {
    case .center: return .center
    case .right: return .right
    case .left, .none: return .left
    }
  }

  var markdownDelimiter: String {
    switch self {
    case .left: return ":---"
    case .center: return ":---:"
    case .right: return "---:"
    case .none: return "---"
    }
  }

  var htmlStyle: String {
    switch self {
    case .center: return " style=\"text-align:center\""
    case .right: return " style=\"text-align:right\""
    case .left: return " style=\"text-align:left\""
    case .none: return ""
    }
  }
}

struct HaruTableCell: Codable, Equatable, Hashable, Sendable {
  var text: String
  var runs: [RichRun]

  init(text: String, runs: [RichRun] = []) {
    self.text = text
    self.runs = runs
  }

  /// Import boundary: parses inline Markdown into semantic text + runs.
  init(_ markdown: String = "") {
    if markdown.isEmpty || !markdown.contains(where: { "*_`~[=".contains($0) }) {
      self.text = markdown
      self.runs = []
    } else {
      let doc = RichDocument(body: markdown, runs: nil, embeds: [], renderObjects: false)
      self.text = doc.body
      self.runs = doc.runs
    }
  }

  var isEmpty: Bool { text.isEmpty }

  /// Export boundary: serializes semantic text + runs to inline GFM Markdown.
  var markdown: String {
    get { Self.serializeMarkdown(text: text, runs: runs) }
    set { self = HaruTableCell(newValue) }
  }

  private static func serializeMarkdown(text: String, runs: [RichRun]) -> String {
    guard !text.isEmpty, !runs.isEmpty else { return text }
    let doc = RichDocument(body: text, runs: runs, embeds: [], renderObjects: false)
    let attr = doc.attributed()
    let ns = attr.string as NSString
    var out = ""
    attr.enumerateAttributes(in: NSRange(location: 0, length: attr.length)) { attrs, span, _ in
      var s = ns.substring(with: span)
      if attrs[RichRun.key("code")] != nil { s = "`\(s)`" }
      if attrs[RichRun.key("bold")] != nil { s = "**\(s)**" }
      if attrs[RichRun.key("italic")] != nil { s = "*\(s)*" }
      if attrs[RichRun.key("strike")] != nil { s = "~~\(s)~~" }
      if attrs[RichRun.key("underline")] != nil { s = "++\(s)++" }
      if attrs[RichRun.key("highlight")] != nil { s = "==\(s)==" }
      if let url = attrs[RichRun.key("url")] as? String, !url.isEmpty {
        s = "[\(s)](\(url))"
      }
      out += s
    }
    return out
  }
}

struct HaruTableRow: Equatable, Hashable, Sendable {
  var cells: [HaruTableCell]

  init(_ cells: [HaruTableCell]) {
    self.cells = cells
  }

  init(strings: [String]) {
    self.cells = strings.map(HaruTableCell.init)
  }
}

struct HaruTableCellPos: Equatable, Hashable, Sendable {
  /// Row 0 is the header row; rows 1...N are body rows.
  var row: Int
  var col: Int
}

struct HaruTableCellRange: Equatable, Hashable, Sendable {
  var anchor: HaruTableCellPos
  var focus: HaruTableCellPos

  var minRow: Int { min(anchor.row, focus.row) }
  var maxRow: Int { max(anchor.row, focus.row) }
  var minCol: Int { min(anchor.col, focus.col) }
  var maxCol: Int { max(anchor.col, focus.col) }

  func contains(row: Int, col: Int) -> Bool {
    row >= minRow && row <= maxRow && col >= minCol && col <= maxCol
  }
}

/// First-class structured GFM table model shared across Tasks, Notes, and Journal.
/// Enforces rectangular shape: every row always has `cells.count == alignments.count`.
struct HaruTableBlock: Equatable, Hashable, Sendable {
  var alignments: [HaruTableAlignment]
  var header: HaruTableRow
  var rows: [HaruTableRow]

  var columnCount: Int { alignments.count }
  /// Total rows including header (row 0 = header, row 1... = body rows).
  var totalRowCount: Int { 1 + rows.count }

  init(alignments: [HaruTableAlignment], header: HaruTableRow, rows: [HaruTableRow]) {
    let width = max(1, max(alignments.count, max(header.cells.count, rows.map(\.cells.count).max() ?? 1)))
    self.alignments = Self.padAlignments(alignments, to: width)
    self.header = Self.padRow(header, to: width)
    self.rows = rows.map { Self.padRow($0, to: width) }
  }

  static func empty(columns: Int = 2, bodyRows: Int = 2) -> Self {
    let cols = max(1, min(columns, 32))
    let rCount = max(1, bodyRows)
    let header = HaruTableRow(strings: Array(repeating: "", count: cols))
    let body = (0..<rCount).map { _ in HaruTableRow(strings: Array(repeating: "", count: cols)) }
    return Self(
      alignments: Array(repeating: .none, count: cols),
      header: header,
      rows: body
    )
  }

  private static func padAlignments(_ list: [HaruTableAlignment], to width: Int) -> [HaruTableAlignment] {
    if list.count == width { return list }
    if list.count > width { return Array(list.prefix(width)) }
    return list + Array(repeating: .none, count: width - list.count)
  }

  private static func padRow(_ row: HaruTableRow, to width: Int) -> HaruTableRow {
    if row.cells.count == width { return row }
    if row.cells.count > width { return HaruTableRow(Array(row.cells.prefix(width))) }
    return HaruTableRow(row.cells + Array(repeating: HaruTableCell(""), count: width - row.cells.count))
  }

  var alignmentCode: String {
    String(alignments.map(\.rawValue))
  }

  func row(at index: Int) -> HaruTableRow {
    index == 0 ? header : rows[index - 1]
  }

  func cell(row: Int, col: Int) -> HaruTableCell {
    guard row >= 0, row < totalRowCount, col >= 0, col < columnCount else { return HaruTableCell("") }
    return self.row(at: row).cells[col]
  }

  // MARK: - Structural Mutations (Immutable -> Single Undoable Transaction)

  func updatingCell(row: Int, col: Int, markdown: String) -> Self {
    let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
    return updatingCell(row: row, col: col, cell: HaruTableCell(normalized))
  }

  func updatingCell(row: Int, col: Int, cell: HaruTableCell) -> Self {
    guard row >= 0, row < totalRowCount, col >= 0, col < columnCount else { return self }
    var copy = self
    var normalized = cell
    if normalized.text.contains("\r\n") {
      normalized.text = normalized.text.replacingOccurrences(of: "\r\n", with: "\n")
    }
    if row == 0 {
      copy.header.cells[col] = normalized
    } else {
      copy.rows[row - 1].cells[col] = normalized
    }
    return copy
  }

  func insertingRow(at totalIndex: Int) -> Self {
    var copy = self
    let bodyIndex = max(0, min(copy.rows.count, totalIndex - 1))
    copy.rows.insert(HaruTableRow(strings: Array(repeating: "", count: columnCount)), at: bodyIndex)
    return copy
  }

  func deletingRow(at totalIndex: Int) -> Self {
    guard totalIndex >= 1, totalIndex < totalRowCount, rows.count > 1 else { return self }
    var copy = self
    copy.rows.remove(at: totalIndex - 1)
    return copy
  }

  func movingRow(from sourceTotal: Int, to destTotal: Int) -> Self {
    guard sourceTotal >= 1, sourceTotal < totalRowCount,
      destTotal >= 1, destTotal < totalRowCount,
      sourceTotal != destTotal
    else { return self }
    var copy = self
    let item = copy.rows.remove(at: sourceTotal - 1)
    copy.rows.insert(item, at: destTotal - 1)
    return copy
  }

  func insertingColumn(at colIndex: Int) -> Self {
    let idx = max(0, min(columnCount, colIndex))
    var copy = self
    copy.alignments.insert(.none, at: idx)
    copy.header.cells.insert(HaruTableCell(""), at: idx)
    for r in copy.rows.indices {
      copy.rows[r].cells.insert(HaruTableCell(""), at: idx)
    }
    return copy
  }

  func deletingColumn(at colIndex: Int) -> Self {
    guard columnCount > 1, colIndex >= 0, colIndex < columnCount else { return self }
    var copy = self
    copy.alignments.remove(at: colIndex)
    copy.header.cells.remove(at: colIndex)
    for r in copy.rows.indices {
      copy.rows[r].cells.remove(at: colIndex)
    }
    return copy
  }

  func movingColumn(from source: Int, to dest: Int) -> Self {
    guard source >= 0, source < columnCount, dest >= 0, dest < columnCount, source != dest else { return self }
    var copy = self
    let align = copy.alignments.remove(at: source)
    copy.alignments.insert(align, at: dest)
    let h = copy.header.cells.remove(at: source)
    copy.header.cells.insert(h, at: dest)
    for r in copy.rows.indices {
      let c = copy.rows[r].cells.remove(at: source)
      copy.rows[r].cells.insert(c, at: dest)
    }
    return copy
  }

  func settingAlignment(_ alignment: HaruTableAlignment, forColumn col: Int) -> Self {
    guard col >= 0, col < columnCount else { return self }
    var copy = self
    copy.alignments[col] = alignment
    return copy
  }

  func clearing(_ selection: HaruTableCellRange) -> Self {
    var copy = self
    for r in max(0, selection.minRow)...min(totalRowCount - 1, selection.maxRow) {
      for c in max(0, selection.minCol)...min(columnCount - 1, selection.maxCol) {
        copy = copy.updatingCell(row: r, col: c, markdown: "")
      }
    }
    return copy
  }

  /// Pastes a rectangular grid of cells starting at `(row, col)`, expanding rows/columns
  /// as needed so the entire operation commits as one undoable transaction.
  func pastingGrid(_ grid: [[String]], atRow startRow: Int, col startCol: Int) -> Self {
    guard !grid.isEmpty else { return self }
    let gridCols = grid.map(\.count).max() ?? 0
    guard gridCols > 0 else { return self }
    let neededCols = max(columnCount, startCol + gridCols)
    let neededTotalRows = max(totalRowCount, startRow + grid.count)
    var copy = self
    if neededCols > copy.columnCount {
      copy = HaruTableBlock(alignments: Self.padAlignments(copy.alignments, to: neededCols),
                            header: Self.padRow(copy.header, to: neededCols),
                            rows: copy.rows.map { Self.padRow($0, to: neededCols) })
    }
    while copy.totalRowCount < neededTotalRows {
      copy.rows.append(HaruTableRow(strings: Array(repeating: "", count: copy.columnCount)))
    }
    for (rOff, rCells) in grid.enumerated() {
      for (cOff, value) in rCells.enumerated() {
        copy = copy.updatingCell(row: startRow + rOff, col: startCol + cOff, markdown: value)
      }
    }
    return copy
  }

  // MARK: - Serialization (GFM Markdown, HTML, TSV)

  static func escapeCellMarkdown(_ raw: String) -> String {
    raw
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .replacingOccurrences(of: "\n", with: "<br>")
      .replacingOccurrences(of: "|", with: "\\|")
  }

  static func unescapeCellMarkdown(_ raw: String) -> String {
    raw
      .replacingOccurrences(of: "<br>", with: "\n")
      .replacingOccurrences(of: "<br/>", with: "\n")
      .replacingOccurrences(of: "<br />", with: "\n")
      .replacingOccurrences(of: "\\|", with: "|")
  }

  func toMarkdown() -> String {
    var lines: [String] = []
    let headCells = header.cells.map { Self.escapeCellMarkdown($0.markdown) }
    lines.append("| " + headCells.joined(separator: " | ") + " |")
    let delims = alignments.map(\.markdownDelimiter)
    lines.append("| " + delims.joined(separator: " | ") + " |")
    for row in rows {
      let cells = row.cells.map { Self.escapeCellMarkdown($0.markdown) }
      lines.append("| " + cells.joined(separator: " | ") + " |")
    }
    return lines.joined(separator: "\n")
  }

  func toTSV(in selection: HaruTableCellRange? = nil) -> String {
    let rStart = selection?.minRow ?? 0
    let rEnd = min(totalRowCount - 1, selection?.maxRow ?? (totalRowCount - 1))
    let cStart = selection?.minCol ?? 0
    let cEnd = min(columnCount - 1, selection?.maxCol ?? (columnCount - 1))
    guard rStart <= rEnd, cStart <= cEnd else { return "" }
    return (rStart...rEnd).map { r in
      (cStart...cEnd).map { c in
        cell(row: r, col: c).markdown
          .replacingOccurrences(of: "\t", with: " ")
          .replacingOccurrences(of: "\n", with: " ")
      }.joined(separator: "\t")
    }.joined(separator: "\n")
  }

  func toHTML(in selection: HaruTableCellRange? = nil) -> String {
    func esc(_ s: String) -> String {
      s.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
        .replacingOccurrences(of: "\n", with: "<br>")
    }
    let rStart = selection?.minRow ?? 0
    let rEnd = min(totalRowCount - 1, selection?.maxRow ?? (totalRowCount - 1))
    let cStart = selection?.minCol ?? 0
    let cEnd = min(columnCount - 1, selection?.maxCol ?? (columnCount - 1))
    guard rStart <= rEnd, cStart <= cEnd else { return "" }
    var html = "<table>"
    if rStart == 0 {
      html += "<thead><tr>"
      for c in cStart...cEnd {
        html += "<th\(alignments[c].htmlStyle)>\(esc(header.cells[c].markdown))</th>"
      }
      html += "</tr></thead>"
    }
    let bodyStart = max(1, rStart)
    if bodyStart <= rEnd {
      html += "<tbody>"
      for r in bodyStart...rEnd {
        html += "<tr>"
        for c in cStart...cEnd {
          html += "<td\(alignments[c].htmlStyle)>\(esc(cell(row: r, col: c).markdown))</td>"
        }
        html += "</tr>"
      }
      html += "</tbody>"
    }
    html += "</table>"
    return html
  }

  /// Encodes this table as a single `\u{fffc}` character with `tableHeader` + `payload` RichRuns,
  /// preserving lossless GFM Markdown serialization, CloudKit sync, and atomic NSUndoManager undo.
  func attributedPayload() -> NSMutableAttributedString {
    let md = toMarkdown()
    let encoded = (try? JSONEncoder().encode(md)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    let attrs: [NSAttributedString.Key: Any] = [
      RichRun.key("tableHeader"): alignmentCode,
      RichRun.key("payload"): encoded,
    ]
    return NSMutableAttributedString(string: "\u{fffc}", attributes: attrs)
  }

  // MARK: - Parsing (GFM Markdown, TSV, Payload)

  static func fromPayload(_ payloadJSON: String) -> Self? {
    guard let data = payloadJSON.data(using: .utf8),
      let md = try? JSONDecoder().decode(String.self, from: data)
    else { return nil }
    return fromMarkdown(md)
  }

  /// Parses a GFM Markdown table string (preserving escaped pipes, inline markup, and column alignments).
  /// Strictly terminates the table at the first blank line or non-table prose line so following
  /// paragraphs are never swallowed as table rows.
  static func fromMarkdown(_ markdown: String) -> Self? {
    let allLines = markdown
      .replacingOccurrences(of: "\r\n", with: "\n")
      .components(separatedBy: "\n")
      .map { $0.trimmingCharacters(in: .whitespaces) }

    // Skip leading blank lines only; internal blank lines terminate the table.
    guard let firstNonEmpty = allLines.firstIndex(where: { !$0.isEmpty }),
      firstNonEmpty + 1 < allLines.count
    else { return nil }

    let headerLine = allLines[firstNonEmpty]
    let delimLine = allLines[firstNonEmpty + 1]
    guard hasUnescapedPipe(headerLine) || hasUnescapedPipe(delimLine) else { return nil }

    let headerCells = splitGFMRow(headerLine)
    let delimCells = splitGFMRow(delimLine)
    guard !headerCells.isEmpty, !delimCells.isEmpty,
      delimCells.allSatisfy({ cell in
        let t = cell.trimmingCharacters(in: .whitespaces)
        return !t.isEmpty && t.allSatisfy { $0 == "-" || $0 == ":" } && t.contains("-")
      })
    else { return nil }

    let alignments: [HaruTableAlignment] = delimCells.map { raw in
      let t = raw.trimmingCharacters(in: .whitespaces)
      let left = t.hasPrefix(":")
      let right = t.hasSuffix(":")
      if left && right { return .center }
      if right { return .right }
      if left { return .left }
      return .none
    }
    let header = HaruTableRow(strings: headerCells.map(unescapeCellMarkdown))

    var bodyRows: [HaruTableRow] = []
    for line in allLines[(firstNonEmpty + 2)...] {
      // A blank line or non-pipe prose/block line terminates the table boundary.
      if line.isEmpty { break }
      if !hasUnescapedPipe(line) { break }
      if line.hasPrefix("#") || line.hasPrefix(">") || line.hasPrefix("```") || line.hasPrefix("~~~") {
        break
      }
      bodyRows.append(HaruTableRow(strings: splitGFMRow(line).map(unescapeCellMarkdown)))
    }
    return Self(
      alignments: alignments,
      header: header,
      rows: bodyRows.isEmpty ? [HaruTableRow(strings: Array(repeating: "", count: headerCells.count))] : bodyRows
    )
  }

  private static func hasUnescapedPipe(_ line: String) -> Bool {
    var escaped = false
    for ch in line {
      if escaped {
        escaped = false
      } else if ch == "\\" {
        escaped = true
      } else if ch == "|" {
        return true
      }
    }
    return false
  }

  static func fromTSV(_ tsv: String) -> [[String]]? {
    let lines = tsv
      .replacingOccurrences(of: "\r\n", with: "\n")
      .components(separatedBy: "\n")
      .filter { !$0.isEmpty }
    guard !lines.isEmpty else { return nil }
    let grid = lines.map { $0.components(separatedBy: "\t") }
    guard grid.contains(where: { $0.count > 1 }) || grid.count > 1 else { return nil }
    return grid
  }

  private static func splitGFMRow(_ line: String) -> [String] {
    var trimmed = line.trimmingCharacters(in: .whitespaces)
    if trimmed.hasPrefix("|") { trimmed.removeFirst() }
    if trimmed.hasSuffix("|") && !trimmed.hasSuffix("\\|") { trimmed.removeLast() }
    var cells: [String] = []
    var current = ""
    var escaped = false
    for ch in trimmed {
      if escaped {
        current.append("\\")
        current.append(ch)
        escaped = false
      } else if ch == "\\" {
        escaped = true
      } else if ch == "|" {
        cells.append(current.trimmingCharacters(in: .whitespaces))
        current = ""
      } else {
        current.append(ch)
      }
    }
    if escaped { current.append("\\") }
    cells.append(current.trimmingCharacters(in: .whitespaces))
    return cells
  }

  // MARK: - Inline Cell Rendering (Reuses Haru RichDocument Inline Marks)

  @MainActor
  static func renderCellAttributed(
    _ markdown: String,
    isHeader: Bool,
    alignment: HaruTableAlignment,
    baseFont: EditorFont
  ) -> NSAttributedString {
    renderCellAttributed(HaruTableCell(markdown), isHeader: isHeader, alignment: alignment, baseFont: baseFont)
  }

  @MainActor
  static func renderCellAttributed(
    _ cell: HaruTableCell,
    isHeader: Bool,
    alignment: HaruTableAlignment,
    baseFont: EditorFont
  ) -> NSMutableAttributedString {
    let font = HaruDocumentTypography.tableFont(header: isHeader, base: baseFont)
    let pStyle = NSMutableParagraphStyle()
    pStyle.alignment = alignment.textAlignment
    pStyle.lineBreakMode = .byWordWrapping
    pStyle.minimumLineHeight = round(20 * HaruDocumentTypography.scale(for: baseFont))
    pStyle.lineHeightMultiple = 1.2

    #if os(macOS)
      let ink = NSColor.labelColor
      let linkColor = NSColor.linkColor
      let codeBg = NSColor.labelColor.withAlphaComponent(0.06)
      let highlightBg = NSColor.systemYellow.withAlphaComponent(0.28)
    #else
      let ink = UIColor.label
      let linkColor = UIColor.link
      let codeBg = UIColor.label.withAlphaComponent(0.06)
      let highlightBg = UIColor.systemYellow.withAlphaComponent(0.28)
    #endif

    let baseAttrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: ink,
      .paragraphStyle: pStyle,
    ]
    guard !cell.text.isEmpty else {
      return NSMutableAttributedString(string: "", attributes: baseAttrs)
    }

    let result = NSMutableAttributedString(string: cell.text, attributes: baseAttrs)
    for run in cell.runs where run.start >= 0 && run.length > 0 && run.start <= result.length - run.length {
      let r = run.range
      result.addAttribute(RichRun.key(run.kind), value: run.value, range: r)
      switch run.kind {
      case "bold":
        #if os(macOS)
          let boldFont = NSFont.systemFont(ofSize: font.pointSize, weight: .semibold)
        #else
          let boldFont = UIFont.systemFont(ofSize: font.pointSize, weight: .semibold)
        #endif
        result.addAttribute(.font, value: boldFont, range: r)
      case "italic":
        #if os(macOS)
          let cur = (result.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont) ?? font
          result.addAttribute(.font, value: NSFontManager.shared.convert(cur, toHaveTrait: .italicFontMask), range: r)
        #else
          let cur = (result.attribute(.font, at: r.location, effectiveRange: nil) as? UIFont) ?? font
          if let desc = cur.fontDescriptor.withSymbolicTraits(cur.fontDescriptor.symbolicTraits.union(.traitItalic)) {
            result.addAttribute(.font, value: UIFont(descriptor: desc, size: cur.pointSize), range: r)
          }
        #endif
      case "code":
        result.addAttributes([
          .font: HaruDocumentTypography.inlineCodeFont(base: baseFont),
          .backgroundColor: codeBg,
        ], range: r)
      case "strike":
        result.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
      case "underline":
        result.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r)
      case "highlight":
        result.addAttribute(.backgroundColor, value: highlightBg, range: r)
      case "url":
        if let url = URL(string: run.value) {
          result.addAttributes([
            .link: url,
            .foregroundColor: linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
          ], range: r)
        }
      default:
        break
      }
    }
    return result
  }

  /// Extracts a semantic `HaruTableCell` (`text` + `runs`) directly from an attributed string
  /// edited in the table cell editor without round-tripping through raw Markdown.
  static func cellFromAttributed(_ attributed: NSAttributedString) -> HaruTableCell {
    let text = attributed.string
    guard !text.isEmpty else { return HaruTableCell(text: "", runs: []) }
    let runs = RichDocument.runs(in: attributed).filter {
      ["bold", "italic", "code", "strike", "underline", "highlight", "url"].contains($0.kind)
    }
    return HaruTableCell(text: text, runs: runs)
  }
}
