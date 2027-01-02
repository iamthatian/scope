import Foundation

/// Immutable TextKit attribute. NSString samples a few positions when hashing
/// long JSON strings, so large tables with similar cells collide in AppKit’s
/// attribute dictionary. Use the full Swift string hash and keep the parsed
/// grid available for layout, clipboard and accessibility.
final class HaruTablePayload: NSObject, NSCopying {
  let table: HaruTableBlock
  let encoded: String
  private let cachedHash: Int

  init(table: HaruTableBlock, encoded: String) {
    self.table = table
    self.encoded = encoded
    cachedHash = encoded.hashValue
  }

  override var hash: Int { cachedHash }
  func copy(with zone: NSZone? = nil) -> Any { self }

  static func table(in attribute: Any?) -> HaruTableBlock? {
    if let payload = attribute as? HaruTablePayload { return payload.table }
    guard let encoded = attribute as? String else { return nil }
    return HaruTableBlock.fromPayload(encoded)
  }
}

enum HaruTableAlignment: Character, Codable, Equatable, Hashable, Sendable {
  case none = "n"
  case left = "l"
  case center = "c"
  case right = "r"

  init(from decoder: Decoder) throws {
    let s = try decoder.singleValueContainer().decode(String.self)
    guard s.count == 1, let alignment = Self(rawValue: s.first!) else { throw CocoaError(.coderReadCorrupt) }
    self = alignment
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(String(rawValue))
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

struct HaruTableRow: Codable, Equatable, Hashable, Sendable {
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
struct HaruTableBlock: Codable, Equatable, Hashable, Sendable {
  var widths: [Int: CGFloat]?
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
    pastingCells(grid.map { $0.map { HaruTableCell($0) } }, atRow: startRow, col: startCol)
  }

  /// Pastes a rectangular grid of cells strictly into an explicit selected cell
  /// rectangle (`minRow...maxRow`, `minCol...maxCol`), repeating (tiling) a smaller
  /// source or clipping a larger source without modifying neighboring cells or
  /// expanding table dimensions (ProseMirror / Audit A22 rectangular paste policy).
  func pastingCells(
    _ grid: [[HaruTableCell]],
    into selection: (minRow: Int, maxRow: Int, minCol: Int, maxCol: Int)
  ) -> Self {
    guard !grid.isEmpty else { return self }
    let srcRows = grid.count
    let srcCols = grid.map(\.count).max() ?? 0
    guard srcCols > 0 else { return self }
    var copy = self
    let loRow = max(0, selection.minRow)
    let hiRow = min(copy.totalRowCount - 1, selection.maxRow)
    let loCol = max(0, selection.minCol)
    let hiCol = min(copy.columnCount - 1, selection.maxCol)
    guard loRow <= hiRow, loCol <= hiCol else { return self }
    for row in loRow...hiRow {
      let srcRow = grid[(row - loRow) % srcRows]
      for col in loCol...hiCol {
        let srcColIdx = (col - loCol) % srcCols
        let value = srcColIdx < srcRow.count ? srcRow[srcColIdx] : HaruTableCell("")
        if row == 0 { copy.header.cells[col] = value }
        else { copy.rows[row - 1].cells[col] = value }
      }
    }
    return copy
  }

  func pastingCells(_ grid: [[HaruTableCell]], atRow startRow: Int, col startCol: Int) -> Self {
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
        let row = startRow + rOff, col = startCol + cOff
        guard row >= 0, col >= 0 else { continue }
        if row == 0 { copy.header.cells[col] = value }
        else { copy.rows[row - 1].cells[col] = value }
      }
    }
    return copy
  }

  // MARK: - Serialization (GFM Markdown, HTML, TSV)

  static func unescapeCellMarkdown(_ raw: String) -> String {
    raw
      .replacingOccurrences(of: "<br>", with: "\n")
      .replacingOccurrences(of: "<br/>", with: "\n")
      .replacingOccurrences(of: "<br />", with: "\n")
      .replacingOccurrences(of: "\\|", with: "|")
  }

  private func representations() -> FragmentRepresentations? {
    let part = attributedPayload()
    let fragment = HaruRichClipboardFragment(text: part.string, runs: RichDocument.runs(in: part), embeds: [])
    guard let data = try? JSONEncoder().encode(fragment) else { return nil }
    return FragmentRepresentations.export(data)
  }

  func toMarkdown() -> String { representations()?.markdown ?? "" }

  func selected(_ selection: HaruTableCellRange?) -> Self? {
    guard let selection else { return self }
    let start = max(0, selection.minRow), end = min(totalRowCount - 1, selection.maxRow)
    let left = max(0, selection.minCol), right = min(columnCount - 1, selection.maxCol)
    guard start <= end, left <= right else { return nil }
    let rows = (start...end).map { r in HaruTableRow((left...right).map { cell(row: r, col: $0) }) }
    var result = Self(alignments: Array(alignments[left...right]), header: rows[0], rows: Array(rows.dropFirst()))
    if let widths {
      result.widths = Dictionary(uniqueKeysWithValues: widths.compactMap { column, width in
        (left...right).contains(column) ? (column - left, width) : nil
      })
    }
    return result
  }

  func toTSV(in selection: HaruTableCellRange? = nil) -> String {
    selected(selection)?.representations()?.tsv ?? ""
  }

  func toHTML(in selection: HaruTableCellRange? = nil) -> String {
    selected(selection)?.representations()?.html ?? ""
  }

  /// Encodes this table as a single `\u{fffc}` character with `tableHeader` + `payload` RichRuns,
  /// carrying the typed cell grid through TextKit and atomic undo.
  func attributedPayload() -> NSMutableAttributedString {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let encoded = (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    let attrs: [NSAttributedString.Key: Any] = [
      RichRun.key("tableHeader"): alignmentCode,
      RichRun.key("payload"): HaruTablePayload(table: self, encoded: encoded),
    ]
    return NSMutableAttributedString(string: "\u{fffc}", attributes: attrs)
  }

  // MARK: - Parsing (GFM Markdown, TSV, Payload)

  static func fromPayload(_ payloadJSON: String) -> Self? {
    guard let data = payloadJSON.data(using: .utf8),
      let table = try? JSONDecoder().decode(Self.self, from: data), table.columnCount > 0,
      table.header.cells.count == table.columnCount,
      table.rows.allSatisfy({ $0.cells.count == table.columnCount })
    else { return nil }
    return table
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

  static func fromTSV(_ tsv: String, allowScalar: Bool = false) -> [[String]]? {
    guard !tsv.isEmpty else { return nil }
    var lines = tsv
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .components(separatedBy: "\n")
    // Only the final record terminator is optional. Interior empty records
    // occupy a full row, including when pasted over populated cells.
    if lines.last == "" { lines.removeLast() }
    guard allowScalar || lines.count > 1 || tsv.contains("\t") else { return nil }
    let grid = lines.map { $0.components(separatedBy: "\t") }
    let blank = Array(repeating: "", count: grid.map(\.count).max() ?? 1)
    return grid.map { $0 == [""] ? blank : $0 }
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
}
